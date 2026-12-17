import 'package:flutter/services.dart';

/// Bridge to Android native audio routing and Foreground Services in MainActivity.kt.
class NativeAndroidBridge {
  static const MethodChannel _channel = MethodChannel('com.loudsound.app/native');

  Future<void> configureMusicAudioRouting() async {
    try {
      await _channel.invokeMethod<bool>('configureMusicAudioRouting');
    } on PlatformException {
      // No-op on non-Android platforms or unit tests
    } on MissingPluginException {
      // Ignore in widget tests
    }
  }

  Future<void> startPlaybackService({
    required String title,
    required String subtitle,
  }) async {
    try {
      await _channel.invokeMethod<bool>('startPlaybackService', {
        'title': title,
        'subtitle': subtitle,
      });
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  Future<void> stopPlaybackService() async {
    try {
      await _channel.invokeMethod<bool>('stopPlaybackService');
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  Future<void> startMediaProjectionService() async {
    try {
      await _channel.invokeMethod<bool>('startMediaProjectionService');
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  Future<void> stopMediaProjectionService() async {
    try {
      await _channel.invokeMethod<bool>('stopMediaProjectionService');
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  Future<void> startInternalAudioCapture() async {
    try {
      await _channel.invokeMethod<bool>('startInternalAudioCapture');
    } on PlatformException catch (e) {
      throw StateError(e.message ?? 'Failed to start internal audio capture (${e.code}).');
    } on MissingPluginException {
      // Ignore in widget tests
    }
  }

  Future<void> stopInternalAudioCapture() async {
    try {
      await _channel.invokeMethod<bool>('stopInternalAudioCapture');
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
  }

  Future<({double db, bool hasAudio, bool active})> getInternalAudioLevelDb() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getInternalAudioLevelDb',
      );
      if (res != null) {
        return (
          db: (res['db'] as num?)?.toDouble() ?? -60.0,
          hasAudio: res['hasAudio'] == true,
          active: res['active'] == true,
        );
      }
    } on PlatformException {
      // Ignore
    } on MissingPluginException {
      // Ignore
    }
    return (db: -60.0, hasAudio: false, active: false);
  }
}

