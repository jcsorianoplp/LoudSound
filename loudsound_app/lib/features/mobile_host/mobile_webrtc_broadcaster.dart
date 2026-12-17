import 'dart:async';
import 'dart:math';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:loudsound_app/core/protocol/sdp_utils.dart';
import 'package:loudsound_app/services/native_android_bridge.dart';

typedef HostSignalSender = void Function(Map<String, dynamic> msg);
typedef CaptureMeterCallback = void Function(double levelDb, String audioStatus);

/// Android 14+ compliant Mobile Host audio broadcaster.
/// Captures internal playback audio via MediaProjection + AudioPlaybackCapture,
/// strips the video track to save mobile data, and streams 192kbps Stereo Opus
/// to all connected listeners.
class MobileWebRtcBroadcaster {
  MobileWebRtcBroadcaster({
    required this.sendSignal,
    required this.nativeBridge,
    required this.onCaptureMeter,
  });

  final HostSignalSender sendSignal;
  final NativeAndroidBridge nativeBridge;
  final CaptureMeterCallback onCaptureMeter;

  MediaStream? _captureStream;
  MediaStreamTrack? _audioTrack;
  final Map<String, RTCPeerConnection> _peers = {};
  List<Map<String, dynamic>> _iceServers = const [];
  Timer? _statsTimer;
  double _lastLevelDb = -60.0;
  String _audioStatus = 'idle';

  double get lastLevelDb => _lastLevelDb;
  String get audioStatus => _audioStatus;
  bool get isCapturing => _audioTrack != null;

  void setIceServers(List<dynamic> rawServers) {
    _iceServers = rawServers
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Strict Android 14+ order:
  /// 1. Request MediaProjection consent
  /// 2. Start Foreground Service of type `mediaProjection`
  /// 3. Call getDisplayMedia with internal audio capture enabled
  Future<void> startCapture() async {
    await stopCapture();

    final granted = await Helper.requestCapturePermission();
    if (!granted) {
      throw StateError('Android screen/audio capture permission was denied.');
    }

    await nativeBridge.startMediaProjectionService();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    final stream = await navigator.mediaDevices.getDisplayMedia({
      'video': {
        'mediaSource': 'screen',
        'width': 160,
        'height': 90,
        'frameRate': 1,
      },
      'audio': {
        'echoCancellation': false,
        'noiseSuppression': false,
        'autoGainControl': false,
        'channelCount': 2,
        'sampleRate': 48000,
      },
    });

    // Discard video tracks immediately so we consume zero video bandwidth on mobile data.
    // Remove before stopping so flutter_webrtc's native track map still has the track ID.
    for (final vTrack in List<MediaStreamTrack>.from(stream.getVideoTracks())) {
      vTrack.enabled = false;
      try {
        await stream.removeTrack(vTrack);
      } catch (_) {}
      try {
        await vTrack.stop();
      } catch (_) {}
    }

    final audioTracks = stream.getAudioTracks();
    if (audioTracks.isEmpty) {
      await stream.dispose();
      await nativeBridge.stopMediaProjectionService();
      _audioStatus = 'capture_blocked';
      onCaptureMeter(-60.0, _audioStatus);
      throw StateError(
        'No internal audio track captured. Your Android device or Spotify version may be blocking AudioPlaybackCapture.',
      );
    }

    _captureStream = stream;
    _audioTrack = audioTracks.first;
    _audioStatus = 'streaming';
    onCaptureMeter(-24.0, _audioStatus);
    _startStatsPolling();
  }

  Future<void> handleOfferRequest(String listenerPeerId) async {
    final track = _audioTrack;
    final stream = _captureStream;
    if (track == null || stream == null) return;

    await closePeer(listenerPeerId);

    final pc = await createPeerConnection({
      'iceServers': _iceServers,
      'sdpSemantics': 'unified-plan',
    });
    _peers[listenerPeerId] = pc;

    await pc.addTrack(track, stream);

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null) return;
      sendSignal({
        'type': 'webrtc.ice',
        'toPeerId': listenerPeerId,
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        },
      });
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        closePeer(listenerPeerId);
      }
    };

    final offer = await pc.createOffer({
      'offerToReceiveAudio': false,
      'offerToReceiveVideo': false,
    });
    final tunedOffer = RTCSessionDescription(
      tuneOpusMusicSdp(offer.sdp ?? ''),
      offer.type,
    );
    await pc.setLocalDescription(tunedOffer);

    sendSignal({
      'type': 'webrtc.offer',
      'toPeerId': listenerPeerId,
      'sdp': tunedOffer.sdp,
      'sdpType': tunedOffer.type ?? 'offer',
    });
  }

  Future<void> handleAnswer({
    required String fromPeerId,
    required String sdp,
    String sdpType = 'answer',
  }) async {
    final pc = _peers[fromPeerId];
    if (pc == null) return;
    await pc.setRemoteDescription(
      RTCSessionDescription(tuneOpusMusicSdp(sdp), sdpType),
    );
  }

  Future<void> handleIceCandidate(
    String fromPeerId,
    Map<String, dynamic> candidateMap,
  ) async {
    final pc = _peers[fromPeerId];
    if (pc == null) return;
    final raw = candidateMap['candidate'] as String?;
    if (raw == null || raw.isEmpty) return;

    await pc.addCandidate(
      RTCIceCandidate(
        raw,
        candidateMap['sdpMid'] as String?,
        (candidateMap['sdpMLineIndex'] as num?)?.toInt(),
      ),
    );
  }

  void _startStatsPolling() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(milliseconds: 800), (_) async {
      if (_peers.isEmpty) return;
      final pc = _peers.values.first;
      try {
        final reports = await pc.getStats();
        for (final report in reports) {
          if (report.type == 'media-source' &&
              report.values['kind'] == 'audio' &&
              report.values['audioLevel'] != null) {
            final level = (report.values['audioLevel'] as num).toDouble();
            final db = 20.0 * (log(max(level, 0.001)) / ln10);
            _lastLevelDb = db.clamp(-60.0, 0.0);
            onCaptureMeter(_lastLevelDb, _audioStatus);
            return;
          }
        }
      } catch (_) {}
    });
  }

  Future<void> closePeer(String peerId) async {
    final pc = _peers.remove(peerId);
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
    }
  }

  Future<void> stopCapture() async {
    _statsTimer?.cancel();
    _statsTimer = null;

    for (final peerId in _peers.keys.toList()) {
      await closePeer(peerId);
    }

    final track = _audioTrack;
    _audioTrack = null;
    if (track != null) {
      try {
        await track.stop();
      } catch (_) {}
    }

    final stream = _captureStream;
    _captureStream = null;
    if (stream != null) {
      try {
        await stream.dispose();
      } catch (_) {}
    }

    await nativeBridge.stopMediaProjectionService();
    _audioStatus = 'offline';
    _lastLevelDb = -60.0;
    onCaptureMeter(_lastLevelDb, _audioStatus);
  }
}

