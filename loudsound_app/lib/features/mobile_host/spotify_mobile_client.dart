import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;
import 'package:loudsound_app/core/config/app_config.dart';
import 'package:loudsound_app/core/protocol/models.dart';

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

    final verifier = _randomUrlSafeString(64);
    final challenge = base64UrlEncode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomUrlSafeString(16);

    final authUri = Uri.https('accounts.spotify.com', '/authorize', {
      'client_id': clientId.trim(),
      'response_type': 'code',
      'redirect_uri': AppBuildConfig.spotifyMobileRedirectUri,
      'code_challenge_method': 'S256',
      'code_challenge': challenge,
      'scope': _scopes,
      'state': state,
    });

    final callbackUrl = await FlutterWebAuth2.authenticate(
      url: authUri.toString(),
      callbackUrlScheme: AppBuildConfig.spotifyMobileCallbackScheme,
    );

    final parsed = Uri.parse(callbackUrl);
    if (parsed.queryParameters['state'] != state) {
      throw StateError('Spotify auth state mismatch.');
    }
    final code = parsed.queryParameters['code'];
    if (code == null || code.isEmpty) {
      final err = parsed.queryParameters['error'] ?? 'cancelled';
      throw StateError('Spotify authorization failed: $err');
    }

    final tokenResp = await _http.post(
      Uri.https('accounts.spotify.com', '/api/token'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': AppBuildConfig.spotifyMobileRedirectUri,
        'client_id': clientId.trim(),
        'code_verifier': verifier,
      },
    );

    if (tokenResp.statusCode != 200) {
      throw StateError('Spotify token exchange failed (${tokenResp.statusCode}).');
    }

    final data = jsonDecode(tokenResp.body) as Map<String, dynamic>;
    await _saveTokens(
      accessToken: data['access_token'] as String,
      refreshToken: data['refresh_token'] as String,
      expiresInSeconds: (data['expires_in'] as num?)?.toInt() ?? 3600,
    );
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
    if (_refreshToken == null) {
      await signInWithPkce();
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
      await signInWithPkce();
      return;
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
      throw StateError('Spotify search failed (${resp.statusCode})');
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

