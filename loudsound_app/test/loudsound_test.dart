import 'package:flutter_test/flutter_test.dart';
import 'package:loudsound_app/core/protocol/models.dart';
import 'package:loudsound_app/core/protocol/sdp_utils.dart';
import 'package:loudsound_app/features/mobile_host/spotify_mobile_client.dart';
import 'package:loudsound_app/main.dart';
import 'package:loudsound_app/services/relay_client.dart';
import 'package:loudsound_app/services/update_checker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Protocol & SDP utilities', () {
    test('tuneOpusMusicSdp injects 192kbps stereo Opus params', () {
      const sdp = 'v=0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;useinbandfec=1\r\n';
      final tuned = tuneOpusMusicSdp(sdp);
      expect(tuned, contains('stereo=1'));
      expect(tuned, contains('sprop-stereo=1'));
      expect(tuned, contains('maxaveragebitrate=192000'));
      expect(tuned, contains('usedtx=0'));
    });

    test('RelayClient.buildWsUri normalizes https and query params', () {
      final uri = RelayClient.buildWsUri(
        relayBaseUrl: 'https://loudsound-relay.example.workers.dev/',
        roomCode: 'kath77',
        role: 'listener',
        displayName: 'Kath',
        passcode: '1234',
      );
      expect(uri.scheme, 'wss');
      expect(uri.path, '/ws/KATH77');
      expect(uri.queryParameters['role'], 'listener');
      expect(uri.queryParameters['name'], 'Kath');
      expect(uri.queryParameters['passcode'], '1234');
    });

    test('RoomSnapshot parses shared queue and playback state', () {
      final snap = RoomSnapshot.fromJson({
        'roomCode': 'KATH77',
        'host': {
          'peerId': 'p_1',
          'name': 'JC Laptop',
          'role': 'host',
          'hostMode': 'pc',
          'joinedAtMs': 1000,
        },
        'listeners': [
          {
            'peerId': 'p_2',
            'name': 'Kath',
            'role': 'listener',
            'hostMode': null,
            'joinedAtMs': 1001,
          }
        ],
        'queue': [
          {
            'itemId': 'q_1',
            'addedBy': 'Kath',
            'addedAtMs': 1002,
            'track': {
              'uri': 'spotify:track:123',
              'id': '123',
              'title': 'lowkey',
              'artists': 'NIKI',
              'album': 'wanna take this downtown?',
              'albumArtUrl': null,
              'durationMs': 171000,
            }
          }
        ],
        'playback': {
          'nowPlaying': null,
          'isPlaying': false,
          'progressMs': 0,
          'durationMs': 0,
          'hostMode': 'pc',
          'audioStatus': 'streaming',
          'captureLevelDb': -18.5,
          'updatedAtMs': 1005,
        }
      });

      expect(snap.host?.hostMode, 'pc');
      expect(snap.listeners.single.name, 'Kath');
      expect(snap.queue.single.addedBy, 'Kath');
      expect(snap.queue.single.track.title, 'lowkey');
    });

    test('AutoAdvanceGuard triggers once near end and debounces', () {
      final guard = AutoAdvanceGuard(thresholdMs: 1800, debounceMs: 5000);
      expect(
        guard.shouldAdvance(
          isPlaying: true,
          progressMs: 178500,
          durationMs: 180000,
          queueLength: 1,
          nowMs: 10000,
        ),
        isTrue,
      );
      expect(
        guard.shouldAdvance(
          isPlaying: true,
          progressMs: 179500,
          durationMs: 180000,
          queueLength: 1,
          nowMs: 11500,
        ),
        isFalse,
      );
    });
    test('UpdateCheckerService.isNewerVersion compares semver tags', () {
      expect(UpdateCheckerService.isNewerVersion('v1.0.3', '1.0.2'), isTrue);
      expect(UpdateCheckerService.isNewerVersion('v1.0.2', '1.0.2'), isFalse);
      expect(UpdateCheckerService.isNewerVersion('v1.1.0', '1.0.9'), isTrue);
      expect(UpdateCheckerService.isNewerVersion('1.0.1', '1.0.2'), isFalse);
    });

    test('SpotifyMobileClient.formatSpotifyError surfaces 403 and redirect hints', () {
      final err403 = SpotifyMobileClient.formatSpotifyError(
        403,
        '{"error":{"status":403,"message":"User not registered in the Developer Dashboard"}}',
        context: 'Spotify search failed',
      );
      expect(err403, contains('User not registered'));
      expect(err403, contains('User Management'));

      final err400 = SpotifyMobileClient.formatSpotifyError(
        400,
        '{"error":"invalid_client","error_description":"Invalid redirect_uri"}',
        context: 'Spotify token exchange failed',
      );
      expect(err400, contains('Invalid redirect_uri'));
      expect(err400, contains('http://127.0.0.1:8765/auth/callback'));
    });
  });

  testWidgets('LobbyScreen renders Join Party and Mobile Host buttons',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const LoudSoundApp());
    await tester.pumpAndSettle();

    expect(find.text('LoudSound'), findsOneWidget);
    expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
    expect(find.text('Join Party (Listen Together)'), findsOneWidget);
    expect(find.text('Host on This Phone (No PC Needed)'), findsOneWidget);
  });
}

