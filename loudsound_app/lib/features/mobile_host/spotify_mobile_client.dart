import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:loudsound_app/core/config/app_config.dart';
import 'package:loudsound_app/core/protocol/models.dart';
import 'package:url_launcher/url_launcher.dart';

/// End-of-track auto-advance detector with debounce (mirrors PC Host behavior).
class AutoAdvanceGuard {
  AutoAdvanceGuard({
    this.thresholdMs = 1800,
    this.debounceMs = 5000,
  });

  final int thresholdMs;
  final int debounceMs;

  int _lastTriggerMs = 0;
  bool _wasPlaying = false;

  bool shouldAdvance({
    required bool isPlaying,
    required int progressMs,
    required int durationMs,
    required int queueLength,
    int? nowMs,
  }) {
    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (queueLength <= 0) {
      _wasPlaying = isPlaying;
      return false;
    }

    if ((ts - _lastTriggerMs) < debounceMs) {
      _wasPlaying = isPlaying;
      return false;
    }

    final nearEnd =
        isPlaying && durationMs > 5000 && (durationMs - progressMs) <= thresholdMs;
    final stoppedAtEnd = _wasPlaying &&
        !isPlaying &&
        durationMs > 5000 &&
        (progressMs == 0 || (durationMs - progressMs) <= thresholdMs + 1500);

    _wasPlaying = isPlaying;
    if (nearEnd || stoppedAtEnd) {
      _lastTriggerMs = ts;
      return true;
    }
    return false;
  }
}

/// Spotify Web API OAuth 2.0 PKCE client used when running Mobile Host Mode on Android.
class SpotifyMobileClient {
  SpotifyMobileClient({
    required this.clientId,
    http.Client? httpClient,
    FlutterSecureStorage? storage,
  })  : _http = httpClient ?? http.Client(),
        _storage = storage ?? const FlutterSecureStorage();

  final String clientId;
  final http.Client _http;
  final FlutterSecureStorage _storage;

  static const _kAccess = 'loudsound.spotify.access';
  static const _kRefresh = 'loudsound.spotify.refresh';
  static const _kExpiresAt = 'loudsound.spotify.expires_at';
  static const _scopes =
      'user-read-playback-state user-modify-playback-state user-read-currently-playing';

  String? _accessToken;
  String? _refreshToken;
  int _expiresAtMs = 0;
  String? _cachedDeviceId;
  HttpServer? _activeAuthServer;

  Future<void> cancelPendingAuth() async {
    final server = _activeAuthServer;
    _activeAuthServer = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> clearSession() async {
    await cancelPendingAuth();
    _accessToken = null;
    _refreshToken = null;
    _expiresAtMs = 0;
    _cachedDeviceId = null;
    await _storage.delete(key: _kAccess);
    await _storage.delete(key: _kRefresh);
    await _storage.delete(key: _kExpiresAt);
  }

  @visibleForTesting
  static String formatSpotifyError(
    int statusCode,
    String body, {
    required String context,
  }) {
    String? detail;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map && err['message'] is String) {
          detail = err['message'] as String;
        } else if (decoded['error_description'] is String) {
          detail = decoded['error_description'] as String;
        } else if (err is String) {
          detail = err;
        }
      }
    } catch (_) {
      // Ignore non-JSON bodies
    }

    final base = detail != null && detail.trim().isNotEmpty
        ? '$context ($statusCode): ${detail.trim()}'
        : '$context ($statusCode)';

    if (statusCode == 403) {
      return '$base. Make sure your Spotify account email is added under Settings > User Management in Spotify Developer Dashboard (and that you have Spotify Premium for playback control).';
    }
    if (statusCode == 400 &&
        (body.contains('redirect_uri') || body.contains('INVALID_CLIENT'))) {
      return '$base. Make sure ${AppBuildConfig.spotifyLoopbackRedirectUri} is added to Redirect URIs in Spotify Developer Dashboard.';
    }
    return base;
  }

  Future<bool> hasStoredSession() async {
    _accessToken ??= await _storage.read(key: _kAccess);
    _refreshToken ??= await _storage.read(key: _kRefresh);
    final rawExp = await _storage.read(key: _kExpiresAt);
    _expiresAtMs = int.tryParse(rawExp ?? '') ?? 0;
    return _refreshToken != null && _refreshToken!.isNotEmpty;
  }

  Future<void> signInWithPkce() async {
    if (clientId.trim().isEmpty) {
      throw StateError('Spotify Client ID is required for Mobile Host Mode.');
    }

    await cancelPendingAuth();

    final verifier = _randomUrlSafeString(64);
    final challenge = base64UrlEncode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomUrlSafeString(16);

    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      AppBuildConfig.spotifyLoopbackPort,
      shared: true,
    );
    _activeAuthServer = server;

    final callbackCompleter = Completer<Uri>();
    final sub = server.listen(
      (HttpRequest req) async {
        if (req.uri.path != '/auth/callback') {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.html;
        req.response.write(_authSuccessHtml());
        await req.response.close();
        if (!callbackCompleter.isCompleted) {
          callbackCompleter.complete(req.uri);
        }
      },
      onError: (Object err) {
        if (!callbackCompleter.isCompleted) {
          callbackCompleter.completeError(err);
        }
      },
    );

    final Uri callbackUri;
    try {
      final authUri = Uri.https('accounts.spotify.com', '/authorize', {
        'client_id': clientId.trim(),
        'response_type': 'code',
        'redirect_uri': AppBuildConfig.spotifyLoopbackRedirectUri,
        'code_challenge_method': 'S256',
        'code_challenge': challenge,
        'scope': _scopes,
        'state': state,
        'show_dialog': 'true',
      });

      final launched = await launchUrl(
        authUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        throw StateError('Could not open browser for Spotify login.');
      }

      callbackUri = await callbackCompleter.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () =>
            throw StateError('Spotify login timed out. Please try again.'),
      );
    } finally {
      await sub.cancel();
      await cancelPendingAuth();
    }

    if (callbackUri.queryParameters['state'] != state) {
      throw StateError('Spotify auth state mismatch.');
    }
    final code = callbackUri.queryParameters['code'];
    if (code == null || code.isEmpty) {
      final err = callbackUri.queryParameters['error'] ?? 'cancelled';
      throw StateError('Spotify authorization failed: $err');
    }

    final tokenResp = await _http.post(
      Uri.https('accounts.spotify.com', '/api/token'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': AppBuildConfig.spotifyLoopbackRedirectUri,
        'client_id': clientId.trim(),
        'code_verifier': verifier,
      },
    );

    if (tokenResp.statusCode != 200) {
      throw StateError(
        formatSpotifyError(
          tokenResp.statusCode,
          tokenResp.body,
          context: 'Spotify token exchange failed',
        ),
      );
    }

    final data = jsonDecode(tokenResp.body) as Map<String, dynamic>;
    await _saveTokens(
      accessToken: data['access_token'] as String,
      refreshToken: data['refresh_token'] as String,
      expiresInSeconds: (data['expires_in'] as num?)?.toInt() ?? 3600,
    );
  }

  String _authSuccessHtml() {
    return '''<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>LoudSound Connected</title>
  <style>
    body { margin:0; font-family: system-ui, sans-serif; background:#0b0e11; color:#fff; display:flex; min-height:100vh; align-items:center; justify-content:center; text-align:center; padding:24px; }
    .card { background:#141920; border-radius:18px; padding:28px 22px; max-width:360px; width:100%; }
    h1 { margin:0 0 10px; font-size:22px; }
    p { margin:0 0 22px; color:#b3bac5; font-size:14px; line-height:1.45; }
    a.btn { display:inline-block; background:#1ed760; color:#04140a; font-weight:700; text-decoration:none; padding:14px 22px; border-radius:14px; font-size:15px; }
  </style>
  <script>
    window.onload = function() { window.location.href = "${AppBuildConfig.spotifyDoneDeepLink}"; };
  </script>
</head>
<body>
  <div class="card">
    <h1>Spotify Connected!</h1>
    <p>You can return to LoudSound now.</p>
    <a class="btn" href="${AppBuildConfig.spotifyDoneDeepLink}">Return to LoudSound</a>
  </div>
</body>
</html>''';
  }

  Future<void> _saveTokens({
    required String accessToken,
    required String refreshToken,
    required int expiresInSeconds,
  }) async {
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    _expiresAtMs =
        DateTime.now().millisecondsSinceEpoch + (expiresInSeconds * 1000);
    await _storage.write(key: _kAccess, value: accessToken);
    await _storage.write(key: _kRefresh, value: refreshToken);
    await _storage.write(key: _kExpiresAt, value: _expiresAtMs.toString());
  }

  Future<String> getAccessToken({bool forceRefresh = false}) async {
    if (_accessToken == null || _refreshToken == null) {
      await hasStoredSession();
    }
    if (_refreshToken == null || _refreshToken!.isEmpty) {
      throw StateError('Spotify not connected. Tap Connect Spotify first.');
    }
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (forceRefresh || _accessToken == null || nowMs >= _expiresAtMs - 60000) {
      await _refreshAccessToken();
    }
    return _accessToken!;
  }

  Future<void> _refreshAccessToken() async {
    final resp = await _http.post(
      Uri.https('accounts.spotify.com', '/api/token'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {
        'grant_type': 'refresh_token',
        'refresh_token': _refreshToken ?? '',
        'client_id': clientId.trim(),
      },
    );
    if (resp.statusCode != 200) {
      throw StateError('Spotify session expired. Tap Connect Spotify to sign in again.');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    await _saveTokens(
      accessToken: data['access_token'] as String,
      refreshToken: (data['refresh_token'] as String?) ?? _refreshToken!,
      expiresInSeconds: (data['expires_in'] as num?)?.toInt() ?? 3600,
    );
  }

  Future<http.Response> _apiRequest(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
  }) async {
    Future<http.Response> sendWith(String token) {
      final uri = Uri.https('api.spotify.com', '/v1$path', query);
      final headers = {
        'Authorization': 'Bearer $token',
        if (body != null) 'Content-Type': 'application/json',
      };
      final encoded = body != null ? jsonEncode(body) : null;
      switch (method) {
        case 'GET':
          return _http.get(uri, headers: headers);
        case 'PUT':
          return _http.put(uri, headers: headers, body: encoded);
        case 'POST':
          return _http.post(uri, headers: headers, body: encoded);
        default:
          throw UnsupportedError('Unsupported method $method');
      }
    }

    var token = await getAccessToken();
    var resp = await sendWith(token);
    if (resp.statusCode == 401) {
      token = await getAccessToken(forceRefresh: true);
      resp = await sendWith(token);
    }
    return resp;
  }

  Future<String?> resolveMobileDeviceId({bool forceRefresh = false}) async {
    if (_cachedDeviceId != null && !forceRefresh) return _cachedDeviceId;
    final resp = await _apiRequest('GET', '/me/player/devices');
    if (resp.statusCode != 200) return null;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final devices = (data['devices'] as List?)?.whereType<Map>().toList() ?? [];
    if (devices.isEmpty) return null;

    // Prefer active Smartphone device, then any Smartphone, then active device
    for (final test in [
      (Map d) => d['is_active'] == true && d['type'] == 'Smartphone',
      (Map d) => d['type'] == 'Smartphone',
      (Map d) => d['is_active'] == true,
    ]) {
      for (final d in devices) {
        if (test(d) && d['id'] != null) {
          _cachedDeviceId = d['id'] as String;
          return _cachedDeviceId;
        }
      }
    }
    _cachedDeviceId = devices.first['id'] as String?;
    return _cachedDeviceId;
  }

  Future<List<Track>> searchTracks(String query) async {
    final resp = await _apiRequest(
      'GET',
      '/search',
      query: {'q': query, 'type': 'track', 'limit': '10'},
    );
    if (resp.statusCode != 200) {
      throw StateError(
        formatSpotifyError(
          resp.statusCode,
          resp.body,
          context: 'Spotify search failed',
        ),
      );
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final items =
        ((data['tracks'] as Map?)?['items'] as List?)?.whereType<Map>() ?? [];
    return items.map(_normalizeSpotifyTrack).toList();
  }

  Future<Map<String, dynamic>?> getPlaybackState() async {
    final resp = await _apiRequest('GET', '/me/player');
    if (resp.statusCode == 204 || resp.statusCode != 200) return null;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawItem = data['item'];
    final track = rawItem is Map ? _normalizeSpotifyTrack(rawItem) : null;
    return {
      'nowPlaying': track?.toJson(),
      'isPlaying': data['is_playing'] == true,
      'progressMs': (data['progress_ms'] as num?)?.toInt() ?? 0,
      'durationMs': track?.durationMs ?? 0,
    };
  }

  Future<void> playTrack(String uri) async {
    var deviceId = await resolveMobileDeviceId();
    var resp = await _apiRequest(
      'PUT',
      '/me/player/play',
      query: deviceId != null ? {'device_id': deviceId} : null,
      body: {'uris': [uri]},
    );
    if (resp.statusCode == 404) {
      deviceId = await resolveMobileDeviceId(forceRefresh: true);
      await _apiRequest(
        'PUT',
        '/me/player/play',
        query: deviceId != null ? {'device_id': deviceId} : null,
        body: {'uris': [uri]},
      );
    }
  }

  Future<void> resume() async {
    final deviceId = await resolveMobileDeviceId();
    await _apiRequest(
      'PUT',
      '/me/player/play',
      query: deviceId != null ? {'device_id': deviceId} : null,
    );
  }

  Future<void> pause() async {
    final deviceId = await resolveMobileDeviceId();
    await _apiRequest(
      'PUT',
      '/me/player/pause',
      query: deviceId != null ? {'device_id': deviceId} : null,
    );
  }

  Future<void> nextTrack() async {
    final deviceId = await resolveMobileDeviceId();
    await _apiRequest(
      'POST',
      '/me/player/next',
      query: deviceId != null ? {'device_id': deviceId} : null,
    );
  }

  Future<void> previousTrack() async {
    final deviceId = await resolveMobileDeviceId();
    await _apiRequest(
      'POST',
      '/me/player/previous',
      query: deviceId != null ? {'device_id': deviceId} : null,
    );
  }

  Future<void> seek(int positionMs) async {
    final deviceId = await resolveMobileDeviceId();
    await _apiRequest(
      'PUT',
      '/me/player/seek',
      query: {
        'position_ms': max(0, positionMs).toString(),
        if (deviceId != null) 'device_id': deviceId,
      },
    );
  }

  Track _normalizeSpotifyTrack(Map raw) {
    final artists = ((raw['artists'] as List?) ?? const [])
        .whereType<Map>()
        .map((a) => (a['name'] ?? '') as String)
        .where((s) => s.isNotEmpty)
        .join(', ');
    final album = (raw['album'] as Map?) ?? const {};
    final images = (album['images'] as List?)?.whereType<Map>().toList() ?? [];
    final artUrl = images.isNotEmpty ? images.first['url'] as String? : null;
    final uri = (raw['uri'] ?? '') as String;
    return Track(
      uri: uri,
      id: (raw['id'] ?? (uri.contains(':') ? uri.split(':').last : '')) as String,
      title: (raw['name'] ?? 'Unknown Track') as String,
      artists: artists.isEmpty ? 'Unknown Artist' : artists,
      album: (album['name'] ?? '') as String,
      albumArtUrl: artUrl,
      durationMs: (raw['duration_ms'] as num?)?.toInt() ?? 0,
    );
  }

  String _randomUrlSafeString(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)]).join();
  }
}

