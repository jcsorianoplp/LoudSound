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
}

