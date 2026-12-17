class AppBuildConfig {
  /// Pre-filled at cloud-build time via `--dart-define=LOUDSOUND_RELAY_URL=...`
  static const String defaultRelayUrl = String.fromEnvironment(
    'LOUDSOUND_RELAY_URL',
    defaultValue: '',
  );

  /// Pre-filled at cloud-build time via `--dart-define=SPOTIFY_CLIENT_ID=...`
  static const String defaultSpotifyClientId = String.fromEnvironment(
    'SPOTIFY_CLIENT_ID',
    defaultValue: '',
  );

  static const String spotifyMobileRedirectUri = 'loudsound://auth/callback';
  static const String spotifyMobileCallbackScheme = 'loudsound';
  static const int spotifyLoopbackPort = 8765;
  static const String spotifyLoopbackRedirectUri =
      'http://127.0.0.1:8765/auth/callback';
  static const String spotifyDoneDeepLink = 'loudsound://auth/done';

  static const String appVersion = '1.0.3';
  static const String githubRepo = 'jcsorianoplp/LoudSound';
  static const String apkAssetName = 'LoudSound-Android.apk';
}

