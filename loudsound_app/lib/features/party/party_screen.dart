import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:loudsound_app/core/protocol/models.dart';
import 'package:loudsound_app/features/party/party_controller.dart';

class PartyScreen extends StatefulWidget {
  const PartyScreen({
    super.key,
    required this.relayUrl,
    required this.roomCode,
    required this.passcode,
    required this.displayName,
    required this.isMobileHost,
    required this.spotifyClientId,
  });

  final String relayUrl;
  final String roomCode;
  final String passcode;
  final String displayName;
  final bool isMobileHost;
  final String spotifyClientId;

  @override
  State<PartyScreen> createState() => _PartyScreenState();
}

class _PartyScreenState extends State<PartyScreen> {
  late final PartyController _controller;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String? _startupError;

  @override
  void initState() {
    super.initState();
    _controller = PartyController(
      relayUrl: widget.relayUrl,
      roomCode: widget.roomCode,
      passcode: widget.passcode,
      displayName: widget.displayName,
      isMobileHost: widget.isMobileHost,
      spotifyClientId: widget.spotifyClientId,
    );
    _controller.start().catchError((Object e) {
      if (!mounted) return;
      setState(() => _startupError = e.toString());
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _controller.dispose();
    super.dispose();
  }

  String _formatMs(int ms) {
    final totalSec = (ms / 1000).floor().clamp(0, 36000);
    final min = totalSec ~/ 60;
    final sec = totalSec % 60;
    return '$min:${sec.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return DefaultTabController(
      length: 2,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final room = _controller.room;
          final playback = room.playback;
          final nowPlaying = playback.nowPlaying;
          final totalListeners =
              room.listeners.length + (room.host != null ? 1 : 0);

          return Scaffold(
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Room ${widget.roomCode.toUpperCase()}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                    ),
                  ),
                  Text(
                    _controller.relayConnected
                        ? '${room.host == null ? 'No Host' : (room.host!.hostMode == 'mobile' ? 'Mobile Host' : 'PC Host')} · $totalListeners tuned in'
                        : 'Connecting to relay...',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ),
              actions: [
                if (widget.isMobileHost)
                  IconButton(
                    tooltip: 'Reconnect Spotify',
                    icon: const Icon(Icons.link_rounded),
                    onPressed: _controller.connectingSpotify
                        ? null
                        : () => _controller.connectSpotify(forceReconnect: true),
                  ),
                if (!widget.isMobileHost) ...[
                  IconButton(
                    tooltip: _controller.isMuted ? 'Unmute' : 'Mute',
                    icon: Icon(
                      _controller.isMuted ? Icons.volume_off : Icons.headphones,
                      color:
                          _controller.audioLive ? cs.primary : Colors.white70,
                    ),
                    onPressed: _controller.toggleMute,
                  ),
                  IconButton(
                    tooltip: 'Reconnect Audio',
                    icon: const Icon(Icons.refresh),
                    onPressed: _controller.reconnectAudio,
                  ),
                ],
              ],
            ),
            body: Column(
              children: [
                if (_startupError != null ||
                    _controller.statusError != null ||
                    _controller.spotifyError != null ||
                    _controller.captureError != null)
                  Container(
                    width: double.infinity,
                    color: cs.error.withValues(alpha: 0.18),
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _startupError ??
                                _controller.spotifyError ??
                                _controller.captureError ??
                                _controller.statusError ??
                                '',
                            style: TextStyle(color: cs.error, fontSize: 13),
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.close, size: 18, color: cs.error),
                          onPressed: () {
                            setState(() => _startupError = null);
                            _controller.clearHostErrors();
                          },
                        ),
                      ],
                    ),
                  ),
                _buildLiveAudioBanner(cs),
                if (widget.isMobileHost) _buildMobileHostControls(cs),
                if (widget.isMobileHost) _buildCaptureMeter(cs, playback),
                _buildNowPlayingCard(cs, nowPlaying, playback),
                const TabBar(
                  tabs: [
                    Tab(icon: Icon(Icons.queue_music), text: 'Party Queue'),
                    Tab(icon: Icon(Icons.search), text: 'Search Spotify'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _buildQueueTab(cs, room.queue),
                      _buildSearchTab(cs),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildLiveAudioBanner(ColorScheme cs) {
    final isLive = _controller.audioLive;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isLive ? cs.primary : Colors.amber,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _controller.audioLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: isLive ? cs.primary : Colors.amber,
              ),
            ),
          ),
          if (!widget.isMobileHost && !isLive)
            TextButton(
              onPressed: _controller.reconnectAudio,
              child: const Text('Tune In'),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileHostControls(ColorScheme cs) {
    final spotifyOk = _controller.spotifyConnected;
    final captureOk = _controller.audioLive;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: spotifyOk
                ? OutlinedButton.icon(
                    onPressed: _controller.connectingSpotify
                        ? null
                        : () =>
                            _controller.connectSpotify(forceReconnect: true),
                    icon: Icon(Icons.check_circle_rounded,
                        size: 18, color: cs.primary),
                    label: const Text(
                      'Spotify Linked',
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                : FilledButton.icon(
                    onPressed: _controller.connectingSpotify
                        ? null
                        : () => _controller.connectSpotify(),
                    icon: _controller.connectingSpotify
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.login_rounded, size: 18),
                    label: Text(
                      _controller.connectingSpotify
                          ? 'Connecting...'
                          : 'Connect Spotify',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: captureOk
                ? OutlinedButton.icon(
                    onPressed: _controller.stopAudioCapture,
                    icon: const Icon(Icons.stop_circle_outlined, size: 18),
                    label: const Text(
                      'Stop Capture',
                      overflow: TextOverflow.ellipsis,
                    ),
                  )
                : FilledButton.icon(
                    onPressed: _controller.startingCapture
                        ? null
                        : _controller.startAudioCapture,
                    icon: _controller.startingCapture
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.graphic_eq_rounded, size: 18),
                    label: Text(
                      _controller.startingCapture
                          ? 'Starting...'
                          : 'Start Capture',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildCaptureMeter(ColorScheme cs, PlaybackState playback) {
    final normalized =
        ((_controller.captureLevelDb + 60.0) / 60.0).clamp(0.0, 1.0);
    final showSilentHint = _controller.audioLive &&
        playback.isPlaying &&
        _controller.captureLevelDb <= -58.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Mobile Host Capture Meter',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                Text(
                  '${_controller.captureLevelDb.toStringAsFixed(0)} dB',
                  style: TextStyle(fontSize: 12, color: cs.primary),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: normalized,
                minHeight: 6,
                backgroundColor: Colors.white12,
                color: normalized > 0.08 ? cs.primary : Colors.amber,
              ),
            ),
            if (showSilentHint) ...[
              const SizedBox(height: 6),
              const Text(
                'Capture is silent (-60 dB). Make sure Spotify is playing and volume is up (some phones restrict Spotify internal capture).',
                style: TextStyle(fontSize: 11, color: Colors.amber),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNowPlayingCard(
    ColorScheme cs,
    Track? track,
    PlaybackState playback,
  ) {
    final durationMs = playback.durationMs > 0 ? playback.durationMs : 1;
    final progressMs = _controller.estimatedProgressMs.clamp(0, durationMs);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: track?.albumArtUrl != null
                        ? CachedNetworkImage(
                            imageUrl: track!.albumArtUrl!,
                            width: 64,
                            height: 64,
                            fit: BoxFit.cover,
                            errorWidget: (context, url, error) =>
                                _artPlaceholder(cs),
                          )
                        : _artPlaceholder(cs),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track?.title ?? 'Nothing Playing Yet',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          track?.artists ??
                              'Search Spotify below to start the party',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.white.withValues(alpha: 0.7),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 6),
                ),
                child: Slider(
                  value: progressMs.toDouble(),
                  max: durationMs.toDouble(),
                  onChangeEnd: (val) => _controller.sendPlaybackControl(
                    'seek',
                    positionMs: val.round(),
                  ),
                  onChanged: (_) {},
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _formatMs(progressMs),
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white60),
                    ),
                    Text(
                      _formatMs(playback.durationMs),
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white60),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    iconSize: 30,
                    icon: const Icon(Icons.skip_previous_rounded),
                    onPressed: () =>
                        _controller.sendPlaybackControl('previous'),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      shape: const CircleBorder(),
                      padding: const EdgeInsets.all(14),
                    ),
                    onPressed: () => _controller.sendPlaybackControl(
                      playback.isPlaying ? 'pause' : 'play',
                    ),
                    child: Icon(
                      playback.isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 30,
                    ),
                  ),
                  const SizedBox(width: 12),
                  IconButton(
                    iconSize: 30,
                    icon: const Icon(Icons.skip_next_rounded),
                    onPressed: () => _controller.sendPlaybackControl('next'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _artPlaceholder(ColorScheme cs) {
    return Container(
      width: 64,
      height: 64,
      color: cs.surfaceContainerHighest,
      child: Icon(Icons.radio_rounded, color: cs.primary, size: 30),
    );
  }

  Widget _buildQueueTab(ColorScheme cs, List<QueueItem> queue) {
    if (queue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'The shared Party Queue is empty.\nSwitch to "Search Spotify" to add songs!',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.65)),
          ),
        ),
      );
    }

    return ReorderableListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: queue.length,
      onReorderItem: _controller.reorderQueue,
      itemBuilder: (context, index) {
        final item = queue[index];
        return Dismissible(
          key: ValueKey(item.itemId),
          direction: DismissDirection.endToStart,
          background: Container(
            color: cs.error.withValues(alpha: 0.8),
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            child: const Icon(Icons.delete_outline, color: Colors.white),
          ),
          onDismissed: (_) => _controller.removeFromQueue(item.itemId),
          child: ListTile(
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: item.track.albumArtUrl != null
                  ? CachedNetworkImage(
                      imageUrl: item.track.albumArtUrl!,
                      width: 46,
                      height: 46,
                      fit: BoxFit.cover,
                    )
                  : Container(
                      width: 46,
                      height: 46,
                      color: cs.surfaceContainerHighest,
                      child: const Icon(Icons.music_note),
                    ),
            ),
            title: Text(
              item.track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${item.track.artists} · Added by ${item.addedBy}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            trailing: ReorderableDragStartListener(
              index: index,
              child: const Icon(Icons.drag_handle, color: Colors.white54),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchTab(ColorScheme cs) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _searchCtrl,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search Spotify songs (up to 10 results)...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        _controller.search('');
                      },
                    )
                  : null,
            ),
            onChanged: (value) {
              _searchDebounce?.cancel();
              _searchDebounce = Timer(
                const Duration(milliseconds: 450),
                () => _controller.search(value),
              );
            },
            onSubmitted: _controller.search,
          ),
        ),
        if (_controller.isSearching)
          const LinearProgressIndicator(minHeight: 2),
        if (_controller.searchError != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _controller.searchError!,
              style: TextStyle(color: cs.error),
            ),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: _controller.searchResults.length,
            itemBuilder: (context, index) {
              final track = _controller.searchResults[index];
              return ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: track.albumArtUrl != null
                      ? CachedNetworkImage(
                          imageUrl: track.albumArtUrl!,
                          width: 46,
                          height: 46,
                          fit: BoxFit.cover,
                        )
                      : Container(
                          width: 46,
                          height: 46,
                          color: cs.surfaceContainerHighest,
                          child: const Icon(Icons.music_note),
                        ),
                ),
                title: Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  track.artists,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Add to Shared Queue',
                      icon: Icon(Icons.add_circle_outline, color: cs.primary),
                      onPressed: () {
                        _controller.addToQueue(track);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Queued "${track.title}"'),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                    IconButton(
                      tooltip: 'Play Now',
                      icon: const Icon(Icons.play_arrow_rounded),
                      onPressed: () =>
                          _controller.addToQueue(track, playNow: true),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
