package com.loudsound.app

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.loudsound.app/native"
    }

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
                        val intent = Intent(this, MediaProjectionService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    }

                    "stopMediaProjectionService" -> {
                        stopService(Intent(this, MediaProjectionService::class.java))
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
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

