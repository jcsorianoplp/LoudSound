import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:loudsound_app/core/protocol/sdp_utils.dart';
import 'package:loudsound_app/services/native_android_bridge.dart';

typedef SendSignalCallback = void Function(Map<String, dynamic> msg);
typedef AudioConnectionStateCallback = void Function(String statusLabel, bool isLive);

/// Receives the live 192kbps Stereo Opus WebRTC audio stream from either PC Host or Mobile Host.
class WebRtcListenerService {
  WebRtcListenerService({
    required this.sendSignal,
    required this.nativeBridge,
    required this.onStateChanged,
  });

  final SendSignalCallback sendSignal;
  final NativeAndroidBridge nativeBridge;
  final AudioConnectionStateCallback onStateChanged;

  RTCPeerConnection? _pc;
  MediaStream? _remoteStream;
  List<Map<String, dynamic>> _iceServers = const [];
  String? _hostPeerId;
  bool _muted = false;

  bool get isMuted => _muted;

  void setIceServers(List<dynamic> rawServers) {
    _iceServers = rawServers
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  void requestAudioStream() {
    onStateChanged('Tuning in...', false);
    sendSignal({'type': 'webrtc.request_offer'});
  }

  Future<void> handleOffer({
    required String fromPeerId,
    required String sdp,
    String sdpType = 'offer',
  }) async {
    await close();
    _hostPeerId = fromPeerId;

    await nativeBridge.configureMusicAudioRouting();

    final config = <String, dynamic>{
      'iceServers': _iceServers,
      'sdpSemantics': 'unified-plan',
    };

    final pc = await createPeerConnection(config);
    _pc = pc;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate == null || _hostPeerId == null) return;
      sendSignal({
        'type': 'webrtc.ice',
        'toPeerId': _hostPeerId,
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        },
      });
    };

    pc.onTrack = (RTCTrackEvent event) async {
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        for (final track in _remoteStream!.getAudioTracks()) {
          track.enabled = !_muted;
        }
      }
      // Keep Android in MODE_NORMAL stereo music routing after track attaches
      await nativeBridge.configureMusicAudioRouting();
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          onStateChanged('LIVE · Stereo Opus', true);
          nativeBridge.configureMusicAudioRouting();
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          onStateChanged('Connecting audio...', false);
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          onStateChanged('Audio dropped — tap Retry', false);
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          onStateChanged('Reconnecting audio...', false);
        default:
          onStateChanged('Standby', false);
      }
    };

    final tunedRemote = RTCSessionDescription(tuneOpusMusicSdp(sdp), sdpType);
    await pc.setRemoteDescription(tunedRemote);

    final answer = await pc.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    final tunedAnswer = RTCSessionDescription(
      tuneOpusMusicSdp(answer.sdp ?? ''),
      answer.type,
    );
    await pc.setLocalDescription(tunedAnswer);

    sendSignal({
      'type': 'webrtc.answer',
      'toPeerId': fromPeerId,
      'sdp': tunedAnswer.sdp,
      'sdpType': tunedAnswer.type ?? 'answer',
    });
  }

  Future<void> handleIceCandidate(Map<String, dynamic> candidateMap) async {
    final pc = _pc;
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

  void toggleMute() {
    _muted = !_muted;
    final stream = _remoteStream;
    if (stream != null) {
      for (final track in stream.getAudioTracks()) {
        track.enabled = !_muted;
      }
    }
  }

  Future<void> close() async {
    final pc = _pc;
    _pc = null;
    _remoteStream = null;
    _hostPeerId = null;
    if (pc != null) {
      try {
        await pc.close();
      } catch (_) {}
    }
  }
}

