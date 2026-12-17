import 'package:material_ui/material_ui.dart';
import 'package:loudsound_app/core/config/app_config.dart';
import 'package:loudsound_app/core/storage/profile_storage.dart';
import 'package:loudsound_app/features/party/party_screen.dart';
import 'package:loudsound_app/services/update_checker.dart';
import 'package:url_launcher/url_launcher.dart';

class LobbyScreen extends StatefulWidget {
  const LobbyScreen({super.key});

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> {
  final _storage = ProfileStorage();
  final _nameCtrl = TextEditingController();
  final _roomCtrl = TextEditingController(text: 'KATH77');
  final _passcodeCtrl = TextEditingController();
  final _relayCtrl = TextEditingController();
  final _spotifyClientIdCtrl = TextEditingController();
  bool _showAdvanced = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadSavedProfile();
  }

  Future<void> _loadSavedProfile() async {
    final saved = await _storage.load();
    if (!mounted) return;
    setState(() {
      _nameCtrl.text = saved.displayName;
      _roomCtrl.text = saved.roomCode.isEmpty ? 'KATH77' : saved.roomCode;
      _passcodeCtrl.text = saved.passcode;
      _relayCtrl.text = saved.relayUrl;
      _spotifyClientIdCtrl.text = saved.spotifyClientId;
      _showAdvanced = saved.relayUrl.isEmpty;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _roomCtrl.dispose();
    _passcodeCtrl.dispose();
    _relayCtrl.dispose();
    _spotifyClientIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _enterRoom({required bool asMobileHost}) async {
    final relay = _relayCtrl.text.trim();
    final room = _roomCtrl.text.trim().toUpperCase();
    final name = _nameCtrl.text.trim();
    final clientId = _spotifyClientIdCtrl.text.trim();

    if (relay.isEmpty) {
      setState(() => _showAdvanced = true);
      _showSnack('Enter your Cloudflare Relay URL (wss://...) first.');
      return;
    }
    if (room.length < 3) {
      _showSnack('Room code must be at least 3 characters.');
      return;
    }
    if (asMobileHost && clientId.isEmpty) {
      setState(() => _showAdvanced = true);
      _showSnack('Enter your Spotify Client ID to host from this phone.');
      return;
    }

    await _storage.save(
      SavedProfile(
        relayUrl: relay,
        roomCode: room,
        passcode: _passcodeCtrl.text.trim(),
        displayName: name.isEmpty ? (asMobileHost ? 'Host' : 'Listener') : name,
        spotifyClientId: clientId,
      ),
    );

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PartyScreen(
          relayUrl: relay,
          roomCode: room,
          passcode: _passcodeCtrl.text.trim(),
          displayName:
              name.isEmpty ? (asMobileHost ? 'Host' : 'Listener') : name,
          isMobileHost: asMobileHost,
          spotifyClientId: clientId,
        ),
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => const _SettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(Icons.radio_rounded,
                              color: cs.primary, size: 32),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'LoudSound',
                                style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.5,
                                ),
                              ),
                              Text(
                                'Private synced Spotify radio',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.white.withValues(alpha: 0.65),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.settings_rounded),
                          tooltip: 'Settings & Updates',
                          onPressed: _openSettingsSheet,
                        ),
                      ],
                    ),
                    const SizedBox(height: 28),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _nameCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Your Name',
                                hintText: 'e.g. JC or Kath',
                                prefixIcon: Icon(Icons.person_outline),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _roomCtrl,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(
                                labelText: 'Room Code',
                                hintText: 'KATH77',
                                prefixIcon: Icon(Icons.tag),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _passcodeCtrl,
                              obscureText: true,
                              decoration: const InputDecoration(
                                labelText: 'Room Passcode (Optional)',
                                prefixIcon: Icon(Icons.lock_outline),
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextButton.icon(
                              onPressed: () => setState(
                                () => _showAdvanced = !_showAdvanced,
                              ),
                              icon: Icon(
                                _showAdvanced
                                    ? Icons.expand_less
                                    : Icons.settings_outlined,
                                size: 18,
                              ),
                              label:
                                  const Text('Server & Mobile Host Settings'),
                            ),
                            if (_showAdvanced) ...[
                              const SizedBox(height: 8),
                              TextField(
                                controller: _relayCtrl,
                                keyboardType: TextInputType.url,
                                decoration: const InputDecoration(
                                  labelText: 'Cloud Relay URL',
                                  hintText:
                                      'wss://loudsound-relay.you.workers.dev',
                                  prefixIcon: Icon(Icons.cloud_outlined),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _spotifyClientIdCtrl,
                                decoration: const InputDecoration(
                                  labelText:
                                      'Spotify Client ID (Only needed for Mobile Host)',
                                  prefixIcon: Icon(Icons.key_outlined),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: () => _enterRoom(asMobileHost: false),
                      icon: const Icon(Icons.headphones_rounded),
                      label: const Text('Join Party (Listen Together)'),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 15,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => _enterRoom(asMobileHost: true),
                      icon: const Icon(Icons.cell_tower_rounded),
                      label: const Text('Host on This Phone (No PC Needed)'),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Plug in your USB earphones before joining. Works over Wi-Fi or mobile data with zero extra apps.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet();

  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  final _checker = UpdateCheckerService();
  bool _checking = true;
  UpdateCheckResult? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _runCheck();
  }

  Future<void> _runCheck() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final res = await _checker.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _result = res;
        _checking = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _checking = false;
      });
    }
  }

  Future<void> _downloadUpdate(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open download link.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final res = _result;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 4, 22, 26),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Settings & Updates',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            'Current version: v${AppBuildConfig.appVersion}',
            style: TextStyle(
              fontSize: 13,
              color: Colors.white.withValues(alpha: 0.65),
            ),
          ),
          const SizedBox(height: 18),
          if (_checking)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 14),
                  Text('Checking GitHub for updates...'),
                ],
              ),
            )
          else if (_error != null) ...[
            Text(
              _error!,
              style: TextStyle(color: cs.error, fontSize: 13),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _runCheck,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ] else if (res != null && res.hasUpdate) ...[
            Row(
              children: [
                Icon(Icons.system_update_rounded, color: cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Update available: v${res.latestVersion}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => _downloadUpdate(res.downloadUrl),
              icon: const Icon(Icons.download_rounded),
              label: const Text('Download Update (APK)'),
            ),
          ] else ...[
            Row(
              children: [
                Icon(Icons.check_circle_outline_rounded, color: cs.primary),
                const SizedBox(width: 10),
                const Text("You're on the latest version"),
              ],
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _runCheck,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Check Again'),
            ),
          ],
        ],
      ),
    );
  }
}
