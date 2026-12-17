import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:loudsound_app/core/protocol/models.dart';
import 'package:loudsound_app/features/mobile_host/mobile_webrtc_broadcaster.dart';
import 'package:loudsound_app/features/mobile_host/spotify_mobile_client.dart';
import 'package:loudsound_app/services/native_android_bridge.dart';
import 'package:loudsound_app/services/relay_client.dart';
import 'package:loudsound_app/services/webrtc_listener.dart';

class PartyController extends ChangeNotifier {
  PartyController({
    required this.relayUrl,
    required this.roomCode,
    required this.passcode,
    required this.displayName,
    required this.isMobileHost,
    this.spotifyClientId = '',
  }) {
    _nativeBridge = NativeAndroidBridge();
    _relay = RelayClient(
      onMessage: _handleRelayMessage,
      onStatusChanged: _handleRelayStatus,
    );
    _listenerAudio = WebRtcListenerService(
      sendSignal: _relay.send,
      nativeBridge: _nativeBridge,
      onStateChanged: (label, isLive) {
        _audioLabel = label;
        _audioLive = isLive;
        notifyListeners();
      },
    );
    _mobileBroadcaster = MobileWebRtcBroadcaster(
      sendSignal: _relay.send,
      nativeBridge: _nativeBridge,
      onCaptureMeter: (db, status) {
        _captureLevelDb = db;
        _mobileAudioStatus = status;
        notifyListeners();
      },
    );
  }

  final String relayUrl;
  final String roomCode;
  final String passcode;
  final String displayName;
  final bool isMobileHost;
  final String spotifyClientId;

  late final NativeAndroidBridge _nativeBridge;
  late final RelayClient _relay;
  late final WebRtcListenerService _listenerAudio;
  late final MobileWebRtcBroadcaster _mobileBroadcaster;
  SpotifyMobileClient? _spotifyMobile;
  final AutoAdvanceGuard _autoAdvanceGuard = AutoAdvanceGuard();

  RoomSnapshot _room = const RoomSnapshot.empty('');
  bool _relayConnected = false;
  String? _statusError;
  String _audioLabel = 'Connecting...';
  bool _audioLive = false;
  double _captureLevelDb = -60.0;
  String _mobileAudioStatus = 'idle';

  bool _searching = false;
  List<Track> _searchResults = const [];
  String? _searchError;
  int _searchReqCounter = 0;
  String _activeSearchReqId = '';

  bool _spotifyConnected = false;
  bool _connectingSpotify = false;
  bool _startingCapture = false;
  String? _spotifyError;
  String? _captureError;

  Timer? _hostPollTimer;
  Timer? _progressTickTimer;
  String? _lastKnownHostPeerId;
  bool _disposed = false;

  RoomSnapshot get room => _room;
  bool get relayConnected => _relayConnected;
  String? get statusError => _statusError;
  bool get spotifyConnected => _spotifyConnected;
  bool get connectingSpotify => _connectingSpotify;
  bool get startingCapture => _startingCapture;
  String? get spotifyError => _spotifyError;
  String? get captureError => _captureError;
  String get audioLabel => isMobileHost
      ? (_mobileBroadcaster.isCapturing
          ? 'BROADCASTING · Stereo Opus'
          : 'Capture inactive')
      : _audioLabel;
  bool get audioLive =>
      isMobileHost ? _mobileBroadcaster.isCapturing : _audioLive;
  bool get isMuted => _listenerAudio.isMuted;
  double get captureLevelDb => _captureLevelDb;
  bool get isSearching => _searching;
  List<Track> get searchResults => _searchResults;
  String? get searchError => _searchError;

  int get estimatedProgressMs {
    final p = _room.playback;
    if (!p.isPlaying || p.updatedAtMs == 0) return p.progressMs;
    final elapsed = DateTime.now().millisecondsSinceEpoch - p.updatedAtMs;
    return (p.progressMs + elapsed)
        .clamp(0, p.durationMs > 0 ? p.durationMs : p.progressMs + elapsed);
  }

  Future<void> start() async {
    _room = RoomSnapshot.empty(roomCode.toUpperCase());

    if (!isMobileHost) {
      await _nativeBridge.configureMusicAudioRouting();
      await _nativeBridge.startPlaybackService(
        title: 'LoudSound · ${roomCode.toUpperCase()}',
        subtitle: 'Live synced radio stream',
      );
    }

    final uri = RelayClient.buildWsUri(
      relayBaseUrl: relayUrl,
      roomCode: roomCode,
      role: isMobileHost ? 'host' : 'listener',
      displayName: displayName,
      passcode: passcode,
      hostMode: isMobileHost ? 'mobile' : null,
    );
    await _relay.connect(uri);

    _progressTickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_disposed && _room.playback.isPlaying) {
        notifyListeners();
      }
    });

    if (isMobileHost) {
      _spotifyMobile = SpotifyMobileClient(clientId: spotifyClientId);
      final hasSession = await _spotifyMobile!.hasStoredSession();
      _spotifyConnected = hasSession;
      if (hasSession) {
        _startHostPolling();
      }
      notifyListeners();
    }
  }

  void _startHostPolling() {
    _hostPollTimer?.cancel();
    _hostPollTimer = Timer.periodic(
      const Duration(milliseconds: 1800),
      (_) => _pollMobileHostSpotify(),
    );
  }

  Future<void> connectSpotify({bool forceReconnect = false}) async {
    if (!isMobileHost || _connectingSpotify) return;
    final spotify = _spotifyMobile ?? SpotifyMobileClient(clientId: spotifyClientId);
    _spotifyMobile = spotify;
    _connectingSpotify = true;
    _spotifyError = null;
    notifyListeners();

    try {
      if (forceReconnect) {
        await spotify.clearSession();
        _spotifyConnected = false;
      }
      await spotify.signInWithPkce();
      if (_disposed) return;
      _spotifyConnected = true;
      _spotifyError = null;
      _startHostPolling();
    } catch (e) {
      if (_disposed) return;
      _spotifyError = e.toString().replaceFirst('Bad state: ', '');
    } finally {
      if (!_disposed) {
        _connectingSpotify = false;
        notifyListeners();
      }
    }
  }

  Future<void> startAudioCapture() async {
    if (!isMobileHost || _startingCapture) return;
    _startingCapture = true;
    _captureError = null;
    notifyListeners();

    try {
      await _mobileBroadcaster.startCapture();
      if (_disposed) return;
      _captureError = null;
      for (final listener in _room.listeners) {
        await _mobileBroadcaster.handleOfferRequest(listener.peerId);
      }
    } catch (e) {
      if (_disposed) return;
      _captureError = e.toString().replaceFirst('Bad state: ', '');
    } finally {
      if (!_disposed) {
        _startingCapture = false;
        notifyListeners();
      }
    }
  }

  Future<void> stopAudioCapture() async {
    if (!isMobileHost) return;
    await _mobileBroadcaster.stopCapture();
    _captureLevelDb = -60.0;
    _mobileAudioStatus = 'offline';
    notifyListeners();
  }

  void clearHostErrors() {
    _spotifyError = null;
    _captureError = null;
    _statusError = null;
    notifyListeners();
  }

  void _handleRelayStatus(bool connected, String? error) {
    if (_disposed) return;
    _relayConnected = connected;
    if (error != null) _statusError = error;
    notifyListeners();
  }

  void _handleRelayMessage(Map<String, dynamic> msg) {
    if (_disposed) return;
    final type = msg['type'] as String? ?? '';

    switch (type) {
      case 'welcome':
        _statusError = null;
        final iceServers = (msg['iceServers'] as List?) ?? const [];
        _listenerAudio.setIceServers(iceServers);
        _mobileBroadcaster.setIceServers(iceServers);
        if (msg['state'] is Map) {
          _applyRoomState(Map<String, dynamic>.from(msg['state'] as Map));
        }
      case 'room.state':
        _applyRoomState(msg);
      case 'search.response':
        if (msg['requestId'] == _activeSearchReqId) {
          _searching = false;
          _searchError = msg['error'] as String?;
          final rawTracks = (msg['tracks'] as List?) ?? const [];
          _searchResults = rawTracks
              .whereType<Map>()
              .map((t) => Track.fromJson(Map<String, dynamic>.from(t)))
              .toList();
          notifyListeners();
        }
      case 'error':
        _statusError = (msg['message'] ?? 'Room error') as String;
        notifyListeners();
      // Listener-side WebRTC
      case 'webrtc.offer':
        if (!isMobileHost &&
            msg['sdp'] is String &&
            msg['fromPeerId'] is String) {
          _listenerAudio.handleOffer(
            fromPeerId: msg['fromPeerId'] as String,
            sdp: msg['sdp'] as String,
            sdpType: (msg['sdpType'] as String?) ?? 'offer',
          );
        }
      // Host-side WebRTC + Spotify bridge
      case 'webrtc.request_offer':
        if (isMobileHost && msg['fromPeerId'] is String) {
          _mobileBroadcaster.handleOfferRequest(msg['fromPeerId'] as String);
        }
      case 'webrtc.answer':
        if (isMobileHost &&
            msg['fromPeerId'] is String &&
            msg['sdp'] is String) {
          _mobileBroadcaster.handleAnswer(
            fromPeerId: msg['fromPeerId'] as String,
            sdp: msg['sdp'] as String,
            sdpType: (msg['sdpType'] as String?) ?? 'answer',
          );
        }
      case 'webrtc.ice':
        if (msg['candidate'] is Map) {
          final cand = Map<String, dynamic>.from(msg['candidate'] as Map);
          if (isMobileHost && msg['fromPeerId'] is String) {
            _mobileBroadcaster.handleIceCandidate(
              msg['fromPeerId'] as String,
              cand,
            );
          } else if (!isMobileHost) {
            _listenerAudio.handleIceCandidate(cand);
          }
        }
      case 'search.request':
        if (isMobileHost) {
          _handleMobileHostSearch(msg);
        }
      case 'playback.command':
        if (isMobileHost) {
          _handleMobileHostPlaybackCommand(msg);
        }
    }
  }

  void _applyRoomState(Map<String, dynamic> rawState) {
    _room = RoomSnapshot.fromJson(rawState);

    if (!isMobileHost) {
      final currentHostId = _room.host?.peerId;
      if (currentHostId != null && currentHostId != _lastKnownHostPeerId) {
        _lastKnownHostPeerId = currentHostId;
        _listenerAudio.requestAudioStream();
      } else if (currentHostId == null) {
        _lastKnownHostPeerId = null;
        _audioLabel = 'Waiting for Host...';
        _audioLive = false;
      }
    }
    notifyListeners();
  }

  // ---- User Actions (Shared by Listener & Mobile Host UI) ----

  void search(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      _searchResults = const [];
      _searchError = null;
      _searching = false;
      notifyListeners();
      return;
    }

    _searchReqCounter += 1;
    _activeSearchReqId = 'req_$_searchReqCounter';
    _searching = true;
    _searchError = null;
    notifyListeners();

    if (isMobileHost && _spotifyMobile != null) {
      _spotifyMobile!.searchTracks(trimmed).then((tracks) {
        if (_disposed) return;
        _searching = false;
        _searchResults = tracks;
        notifyListeners();
      }).catchError((Object e) {
        if (_disposed) return;
        _searching = false;
        _searchError = e.toString();
        notifyListeners();
      });
      return;
    }

    _relay.send({
      'type': 'search.request',
      'requestId': _activeSearchReqId,
      'query': trimmed,
    });
  }

  void addToQueue(Track track, {bool playNow = false}) {
    _relay.send({
      'type': 'queue.add',
      'track': track.toJson(),
      'playNow': playNow,
    });
  }

  void removeFromQueue(String itemId) {
    _relay.send({'type': 'queue.remove', 'itemId': itemId});
  }

  void reorderQueue(int oldIndex, int newIndex) {
    _relay.send({
      'type': 'queue.reorder',
      'oldIndex': oldIndex,
      'newIndex': newIndex,
    });
  }

  void sendPlaybackControl(String action, {int? positionMs}) {
    _relay.send({
      'type': 'playback.control',
      'action': action,
      if (positionMs != null) 'positionMs': positionMs,
    });
  }

  void reconnectAudio() {
    if (!isMobileHost) {
      _listenerAudio.requestAudioStream();
    }
  }

  void toggleMute() {
    if (!isMobileHost) {
      _listenerAudio.toggleMute();
      notifyListeners();
    }
  }

  // ---- Mobile Host Mode Spotify Bridge ----

  Future<void> _handleMobileHostSearch(Map<String, dynamic> msg) async {
    final spotify = _spotifyMobile;
    if (spotify == null) return;
    final requestId = msg['requestId'] ?? '';
    final requester = msg['requesterPeerId'] ?? '';
    final query = (msg['query'] ?? '') as String;
    try {
      final tracks = await spotify.searchTracks(query);
      _relay.send({
        'type': 'search.response',
        'requestId': requestId,
        'requesterPeerId': requester,
        'tracks': tracks.map((t) => t.toJson()).toList(),
        'error': null,
      });
    } catch (e) {
      _relay.send({
        'type': 'search.response',
        'requestId': requestId,
        'requesterPeerId': requester,
        'tracks': const [],
        'error': e.toString(),
      });
    }
  }

  Future<void> _handleMobileHostPlaybackCommand(
      Map<String, dynamic> msg) async {
    final spotify = _spotifyMobile;
    if (spotify == null) return;
    final action = msg['action'] as String? ?? '';
    try {
      switch (action) {
        case 'play_track':
          final track = msg['track'];
          if (track is Map && track['uri'] is String) {
            await spotify.playTrack(track['uri'] as String);
          }
        case 'play':
          await spotify.resume();
        case 'pause':
          await spotify.pause();
        case 'next':
          await spotify.nextTrack();
        case 'previous':
          await spotify.previousTrack();
        case 'seek':
          await spotify.seek((msg['positionMs'] as num?)?.toInt() ?? 0);
      }
    } catch (e) {
      _statusError = 'Spotify command failed: $e';
      notifyListeners();
    }
  }

  Future<void> _pollMobileHostSpotify() async {
    final spotify = _spotifyMobile;
    if (spotify == null || !_relayConnected) return;
    try {
      final state = await spotify.getPlaybackState();
      final isPlaying = state?['isPlaying'] == true;
      final progressMs = (state?['progressMs'] as num?)?.toInt() ?? 0;
      final durationMs = (state?['durationMs'] as num?)?.toInt() ?? 0;

      _relay.send({
        'type': 'host.playback_update',
        'playback': {
          'nowPlaying': state?['nowPlaying'],
          'isPlaying': isPlaying,
          'progressMs': progressMs,
          'durationMs': durationMs,
          'audioStatus': _mobileAudioStatus,
          'captureLevelDb': double.parse(_captureLevelDb.toStringAsFixed(1)),
        },
      });

      if (_autoAdvanceGuard.shouldAdvance(
        isPlaying: isPlaying,
        progressMs: progressMs,
        durationMs: durationMs,
        queueLength: _room.queue.length,
      )) {
        _relay.send({'type': 'queue.pop_next'});
      }
    } catch (_) {
      // Transient polling errors ignored
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _hostPollTimer?.cancel();
    _progressTickTimer?.cancel();
    unawaited(_cleanupAsync());
    super.dispose();
  }

  Future<void> _cleanupAsync() async {
    await _spotifyMobile?.cancelPendingAuth();
    await _listenerAudio.close();
    await _mobileBroadcaster.stopCapture();
    await _nativeBridge.stopPlaybackService();
    await _relay.disconnect();
  }
}
