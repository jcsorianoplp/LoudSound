import 'package:shared_preferences/shared_preferences.dart';
import 'package:loudsound_app/core/config/app_config.dart';

class SavedProfile {
  const SavedProfile({
    required this.relayUrl,
    required this.roomCode,
    required this.passcode,
    required this.displayName,
    required this.spotifyClientId,
  });

  final String relayUrl;
  final String roomCode;
  final String passcode;
  final String displayName;
  final String spotifyClientId;
}

class ProfileStorage {
  static const _kRelayUrl = 'loudsound.relay_url';
  static const _kRoomCode = 'loudsound.room_code';
  static const _kPasscode = 'loudsound.passcode';
  static const _kDisplayName = 'loudsound.display_name';
  static const _kSpotifyClientId = 'loudsound.spotify_client_id';

  Future<SavedProfile> load() async {
    final prefs = await SharedPreferences.getInstance();
    return SavedProfile(
      relayUrl: prefs.getString(_kRelayUrl) ?? AppBuildConfig.defaultRelayUrl,
      roomCode: prefs.getString(_kRoomCode) ?? 'KATH77',
      passcode: prefs.getString(_kPasscode) ?? '',
      displayName: prefs.getString(_kDisplayName) ?? '',
      spotifyClientId:
          prefs.getString(_kSpotifyClientId) ?? AppBuildConfig.defaultSpotifyClientId,
    );
  }

  Future<void> save(SavedProfile profile) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kRelayUrl, profile.relayUrl.trim());
    await prefs.setString(_kRoomCode, profile.roomCode.trim().toUpperCase());
    await prefs.setString(_kPasscode, profile.passcode.trim());
    await prefs.setString(_kDisplayName, profile.displayName.trim());
    await prefs.setString(_kSpotifyClientId, profile.spotifyClientId.trim());
  }
}

