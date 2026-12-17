package com.loudsound.app

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.audio.AudioProcessingAdapter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Captures Android internal playback audio via AudioPlaybackCapture (API 29+)
 * and injects it directly into flutter_webrtc's capture pipeline, replacing
 * microphone samples so listeners hear stereo music without ambient mic noise.
 */
class InternalAudioCapturer(
    private val mediaProjection: MediaProjection
) : AudioProcessingAdapter.ExternalAudioFrameProcessing {

    companion object {
        private const val TAG = "InternalAudioCapturer"
        private const val CAPTURE_SAMPLE_RATE = 48000
        private const val RING_FRAMES = 7200 // ~150 ms at 48 kHz
        private const val MAX_QUEUED_FRAMES = 4800 // ~100 ms latency cap
    }

    private val lock = Any()
    private val ringBuffer = ShortArray(RING_FRAMES * 2) // interleaved stereo L, R
    private var readFrame = 0
    private var writeFrame = 0
    private var availableFrames = 0

    private val stopped = AtomicBoolean(false)
    private var audioRecord: AudioRecord? = null
    private var readerThread: Thread? = null
    private var captureChannels = 2
    private var projectionCallback: MediaProjection.Callback? = null

    @Volatile
    var currentLevelDb: Double = -60.0
        private set

    @Volatile
    var hasNonSilentAudio: Boolean = false
        private set

    @Volatile
    private var webrtcSampleRate: Int = CAPTURE_SAMPLE_RATE

    @Volatile
    private var webrtcChannels: Int = 1

    @SuppressLint("MissingPermission")
    fun start() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            throw IllegalStateException("Internal audio capture requires Android 10 (API 29) or higher.")
        }

        val cb = object : MediaProjection.Callback() {
            override fun onStop() {
                stop()
            }
        }
        projectionCallback = cb
        mediaProjection.registerCallback(cb, Handler(Looper.getMainLooper()))

        val captureConfig = AudioPlaybackCaptureConfiguration.Builder(mediaProjection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
            .build()

        var record: AudioRecord? = null
        var channels = 2

        for (candidateChannels in intArrayOf(2, 1)) {
            val channelMask = if (candidateChannels == 2) {
                AudioFormat.CHANNEL_IN_STEREO
            } else {
                AudioFormat.CHANNEL_IN_MONO
            }
            val minBytes = AudioRecord.getMinBufferSize(
                CAPTURE_SAMPLE_RATE,
                channelMask,
                AudioFormat.ENCODING_PCM_16BIT
            )
            val bufferBytes = max(minBytes, CAPTURE_SAMPLE_RATE / 10 * candidateChannels * 2)
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(CAPTURE_SAMPLE_RATE)
                .setChannelMask(channelMask)
                .build()
            val candidate = AudioRecord.Builder()
                .setAudioPlaybackCaptureConfig(captureConfig)
                .setAudioFormat(format)
                .setBufferSizeInBytes(bufferBytes)
                .build()

            if (candidate.state == AudioRecord.STATE_INITIALIZED) {
                record = candidate
                channels = candidateChannels
                break
            } else {
                candidate.release()
            }
        }

        val activeRecord = record
            ?: throw IllegalStateException("Failed to initialize AudioPlaybackCapture AudioRecord.")
        audioRecord = activeRecord
        captureChannels = channels

        val apc = FlutterWebRTCPlugin.sharedSingleton?.getAudioProcessingController()
            ?: throw IllegalStateException("WebRTC audio processor not initialized yet.")
        apc.capturePostProcessing.addProcessor(this)

        activeRecord.startRecording()

        val thread = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            val chunkFrames = 480 // 10 ms at 48 kHz
            val readBuf = ShortArray(chunkFrames * captureChannels)

            while (!stopped.get()) {
                val readSamples = activeRecord.read(readBuf, 0, readBuf.size)
                if (readSamples <= 0) {
                    continue
                }

                var sumSq = 0.0
                for (i in 0 until readSamples) {
                    val s = readBuf[i].toDouble()
                    sumSq += s * s
                }
                val rms = sqrt(sumSq / readSamples)
                val db = (20.0 * log10(max(rms / 32768.0, 1e-3))).coerceIn(-60.0, 0.0)
                currentLevelDb = db
                if (db > -52.0) {
                    hasNonSilentAudio = true
                }

                val framesRead = readSamples / captureChannels
                pushToRing(readBuf, framesRead, captureChannels)
            }
        }, "LoudSoundInternalAudio")
        readerThread = thread
        thread.start()
    }

    private fun pushToRing(samples: ShortArray, frames: Int, channels: Int) {
        synchronized(lock) {
            for (f in 0 until frames) {
                val l: Short
                val r: Short
                if (channels >= 2) {
                    l = samples[f * 2]
                    r = samples[f * 2 + 1]
                } else {
                    l = samples[f]
                    r = l
                }
                val base = writeFrame * 2
                ringBuffer[base] = l
                ringBuffer[base + 1] = r
                writeFrame = (writeFrame + 1) % RING_FRAMES
                if (availableFrames < RING_FRAMES) {
                    availableFrames++
                } else {
                    readFrame = (readFrame + 1) % RING_FRAMES
                }
            }
            if (availableFrames > MAX_QUEUED_FRAMES) {
                val drop = availableFrames - MAX_QUEUED_FRAMES
                readFrame = (readFrame + drop) % RING_FRAMES
                availableFrames -= drop
            }
        }
    }

    private fun popStereoFrames(outL: FloatArray, outR: FloatArray, count: Int) {
        synchronized(lock) {
            for (i in 0 until count) {
                if (availableFrames > 0) {
                    val base = readFrame * 2
                    outL[i] = ringBuffer[base].toFloat()
                    outR[i] = ringBuffer[base + 1].toFloat()
                    readFrame = (readFrame + 1) % RING_FRAMES
                    availableFrames--
                } else {
                    outL[i] = 0f
                    outR[i] = 0f
                }
            }
        }
    }

    override fun initialize(sampleRateHz: Int, numChannels: Int) {
        webrtcSampleRate = if (sampleRateHz > 0) sampleRateHz else CAPTURE_SAMPLE_RATE
        webrtcChannels = if (numChannels > 0) numChannels else 1
    }

    override fun reset(newRate: Int) {
        if (newRate > 0) {
            webrtcSampleRate = newRate
        }
    }

    override fun process(numBands: Int, numFrames: Int, buffer: ByteBuffer) {
        if (stopped.get() || numFrames <= 0) return

        buffer.order(ByteOrder.nativeOrder())
        val cap = buffer.capacity()
        val rate = if (webrtcSampleRate > 0) webrtcSampleRate else CAPTURE_SAMPLE_RATE
        val srcFrames = max(1, (numFrames.toLong() * CAPTURE_SAMPLE_RATE / rate).toInt())

        val srcL = FloatArray(srcFrames)
        val srcR = FloatArray(srcFrames)
        popStereoFrames(srcL, srcR, srcFrames)

        val expectedFloatMono = numFrames * 4
        val expectedFloatMulti = numFrames * webrtcChannels * 4
        val expectedShortMulti = numFrames * webrtcChannels * 2

        if (cap == expectedFloatMono) {
            val fb = buffer.asFloatBuffer()
            fb.rewind()
            for (i in 0 until numFrames) {
                val srcIdx = ((i.toLong() * srcFrames) / numFrames).toInt().coerceIn(0, srcFrames - 1)
                fb.put(i, (srcL[srcIdx] + srcR[srcIdx]) * 0.5f)
            }
        } else if (cap == expectedFloatMulti && webrtcChannels >= 2) {
            val fb = buffer.asFloatBuffer()
            fb.rewind()
            for (i in 0 until numFrames) {
                val srcIdx = ((i.toLong() * srcFrames) / numFrames).toInt().coerceIn(0, srcFrames - 1)
                fb.put(i, srcL[srcIdx])
                fb.put(numFrames + i, srcR[srcIdx])
            }
        } else if (cap == expectedShortMulti) {
            val sb = buffer.asShortBuffer()
            sb.rewind()
            for (i in 0 until numFrames) {
                val srcIdx = ((i.toLong() * srcFrames) / numFrames).toInt().coerceIn(0, srcFrames - 1)
                if (webrtcChannels >= 2) {
                    sb.put(i * 2, srcL[srcIdx].toInt().coerceIn(-32768, 32767).toShort())
                    sb.put(i * 2 + 1, srcR[srcIdx].toInt().coerceIn(-32768, 32767).toShort())
                } else {
                    val mono = ((srcL[srcIdx] + srcR[srcIdx]) * 0.5f).toInt().coerceIn(-32768, 32767).toShort()
                    sb.put(i, mono)
                }
            }
        } else {
            // Unknown buffer layout: zero it out so microphone audio never leaks
            buffer.rewind()
            for (i in 0 until cap) {
                buffer.put(i, 0)
            }
        }
    }

    fun stop() {
        if (!stopped.compareAndSet(false, true)) return

        try {
            FlutterWebRTCPlugin.sharedSingleton
                ?.getAudioProcessingController()
                ?.capturePostProcessing
                ?.removeProcessor(this)
        } catch (e: Exception) {
            Log.w(TAG, "Error removing audio processor", e)
        }

        try {
            readerThread?.interrupt()
        } catch (_: Exception) {}
        readerThread = null

        try {
            audioRecord?.stop()
        } catch (_: Exception) {}
        try {
            audioRecord?.release()
        } catch (_: Exception) {}
        audioRecord = null

        try {
            projectionCallback?.let { mediaProjection.unregisterCallback(it) }
        } catch (_: Exception) {}
        projectionCallback = null

        try {
            mediaProjection.stop()
        } catch (_: Exception) {}

        currentLevelDb = -60.0
    }
}
