package com.loudsound.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.loudsound.app/native"
        private const val REQ_RECORD_AUDIO = 4101
        private const val REQ_MEDIA_PROJECTION = 4102
    }

    private var pendingCaptureResult: MethodChannel.Result? = null
    private var internalAudioCapturer: InternalAudioCapturer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "configureMusicAudioRouting" -> {
                        configureMusicAudioRouting()
                        result.success(true)
                    }

                    "startPlaybackService" -> {
                        val title = call.argument<String>("title") ?: "LoudSound Radio"
                        val subtitle = call.argument<String>("subtitle") ?: "Live stereo stream active"
                        val intent = Intent(this, LoudSoundPlaybackService::class.java).apply {
                            putExtra("title", title)
                            putExtra("subtitle", subtitle)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    }

                    "stopPlaybackService" -> {
                        stopService(Intent(this, LoudSoundPlaybackService::class.java))
                        result.success(true)
                    }

                    "startMediaProjectionService" -> {
                        startMediaProjectionForegroundService()
                        result.success(true)
                    }

                    "stopMediaProjectionService" -> {
                        stopService(Intent(this, MediaProjectionService::class.java))
                        result.success(true)
                    }

                    "startInternalAudioCapture" -> {
                        stopInternalAudioCaptureInternal()
                        pendingCaptureResult?.error(
                            "CANCELED",
                            "Superseded by a new capture request.",
                            null
                        )
                        pendingCaptureResult = result

                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                            == PackageManager.PERMISSION_GRANTED
                        ) {
                            launchMediaProjectionPrompt()
                        } else {
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_RECORD_AUDIO
                            )
                        }
                    }

                    "stopInternalAudioCapture" -> {
                        stopInternalAudioCaptureInternal()
                        result.success(true)
                    }

                    "getInternalAudioLevelDb" -> {
                        val capturer = internalAudioCapturer
                        result.success(
                            mapOf(
                                "db" to (capturer?.currentLevelDb ?: -60.0),
                                "hasAudio" to (capturer?.hasNonSilentAudio ?: false),
                                "active" to (capturer != null)
                            )
                        )
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun startMediaProjectionForegroundService() {
        val intent = Intent(this, MediaProjectionService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun stopInternalAudioCaptureInternal() {
        internalAudioCapturer?.stop()
        internalAudioCapturer = null
        stopService(Intent(this, MediaProjectionService::class.java))
    }

    private fun launchMediaProjectionPrompt() {
        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (manager == null) {
            pendingCaptureResult?.error(
                "UNAVAILABLE",
                "MediaProjectionManager is not available on this device.",
                null
            )
            pendingCaptureResult = null
            return
        }
        startActivityForResult(manager.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted) {
                launchMediaProjectionPrompt()
            } else {
                pendingCaptureResult?.error(
                    "MIC_PERMISSION_DENIED",
                    "Audio permission is required to initialize WebRTC internal audio capture.",
                    null
                )
                pendingCaptureResult = null
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_MEDIA_PROJECTION) return

        val pending = pendingCaptureResult
        pendingCaptureResult = null
        if (pending == null) return

        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.error(
                "CAPTURE_DENIED",
                "Android screen/audio capture permission was denied.",
                null
            )
            return
        }

        startMediaProjectionForegroundService()
        Handler(Looper.getMainLooper()).postDelayed({
            try {
                val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                val projection = manager.getMediaProjection(resultCode, data)
                    ?: throw IllegalStateException("MediaProjection returned null.")
                val capturer = InternalAudioCapturer(projection)
                capturer.start()
                internalAudioCapturer = capturer
                pending.success(true)
            } catch (e: Exception) {
                stopInternalAudioCaptureInternal()
                pending.error(
                    "CAPTURE_FAILED",
                    e.message ?: "Failed to start internal audio capture.",
                    null
                )
            }
        }, 250)
    }

    override fun onDestroy() {
        stopInternalAudioCaptureInternal()
        super.onDestroy()
    }

    /**
     * Prevents WebRTC from locking Android into low-fidelity mono voice-call mode
     * (MODE_IN_COMMUNICATION) so plugged-in USB earphones receive full stereo music audio.
     */
    private fun configureMusicAudioRouting() {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        audioManager.mode = AudioManager.MODE_NORMAL
        audioManager.isSpeakerphoneOn = false
    }
}
