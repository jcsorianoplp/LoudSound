class Track {
  const Track({
    required this.uri,
    required this.id,
    required this.title,
    required this.artists,
    required this.album,
    required this.albumArtUrl,
    required this.durationMs,
  });

  final String uri;
  final String id;
  final String title;
  final String artists;
  final String album;
  final String? albumArtUrl;
  final int durationMs;

  factory Track.fromJson(Map<String, dynamic> json) {
    final uri = (json['uri'] ?? '') as String;
    return Track(
      uri: uri,
      id: (json['id'] ?? (uri.contains(':') ? uri.split(':').last : '')) as String,
      title: (json['title'] ?? 'Unknown Track') as String,
      artists: (json['artists'] ?? 'Unknown Artist') as String,
      album: (json['album'] ?? '') as String,
      albumArtUrl: json['albumArtUrl'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'uri': uri,
        'id': id,
        'title': title,
        'artists': artists,
        'album': album,
        'albumArtUrl': albumArtUrl,
        'durationMs': durationMs,
      };
}

class QueueItem {
  const QueueItem({
    required this.itemId,
    required this.track,
    required this.addedBy,
    required this.addedAtMs,
  });

  final String itemId;
  final Track track;
  final String addedBy;
  final int addedAtMs;

  factory QueueItem.fromJson(Map<String, dynamic> json) {
    return QueueItem(
      itemId: (json['itemId'] ?? '') as String,
      track: Track.fromJson(Map<String, dynamic>.from(json['track'] as Map)),
      addedBy: (json['addedBy'] ?? 'Listener') as String,
      addedAtMs: (json['addedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'itemId': itemId,
        'track': track.toJson(),
        'addedBy': addedBy,
        'addedAtMs': addedAtMs,
      };
}

class PeerSummary {
  const PeerSummary({
    required this.peerId,
    required this.name,
    required this.role,
    required this.hostMode,
    required this.joinedAtMs,
  });

  final String peerId;
  final String name;
  final String role;
  final String? hostMode;
  final int joinedAtMs;

  factory PeerSummary.fromJson(Map<String, dynamic> json) {
    return PeerSummary(
      peerId: (json['peerId'] ?? '') as String,
      name: (json['name'] ?? 'Listener') as String,
      role: (json['role'] ?? 'listener') as String,
      hostMode: json['hostMode'] as String?,
      joinedAtMs: (json['joinedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class PlaybackState {
  const PlaybackState({
    required this.nowPlaying,
    required this.isPlaying,
    required this.progressMs,
    required this.durationMs,
    required this.hostMode,
    required this.audioStatus,
    required this.captureLevelDb,
    required this.updatedAtMs,
  });

  final Track? nowPlaying;
  final bool isPlaying;
  final int progressMs;
  final int durationMs;
  final String? hostMode;
  final String audioStatus;
  final double? captureLevelDb;
  final int updatedAtMs;

  const PlaybackState.empty()
      : nowPlaying = null,
        isPlaying = false,
        progressMs = 0,
        durationMs = 0,
        hostMode = null,
        audioStatus = 'offline',
        captureLevelDb = null,
        updatedAtMs = 0;

  factory PlaybackState.fromJson(Map<String, dynamic> json) {
    final rawTrack = json['nowPlaying'];
    return PlaybackState(
      nowPlaying: rawTrack is Map
          ? Track.fromJson(Map<String, dynamic>.from(rawTrack))
          : null,
      isPlaying: json['isPlaying'] == true,
      progressMs: (json['progressMs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      hostMode: json['hostMode'] as String?,
      audioStatus: (json['audioStatus'] ?? 'offline') as String,
      captureLevelDb: (json['captureLevelDb'] as num?)?.toDouble(),
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class RoomSnapshot {
  const RoomSnapshot({
    required this.roomCode,
    required this.host,
    required this.listeners,
    required this.queue,
    required this.playback,
  });

  final String roomCode;
  final PeerSummary? host;
  final List<PeerSummary> listeners;
  final List<QueueItem> queue;
  final PlaybackState playback;

  const RoomSnapshot.empty(this.roomCode)
      : host = null,
        listeners = const [],
        queue = const [],
        playback = const PlaybackState.empty();

  factory RoomSnapshot.fromJson(Map<String, dynamic> json) {
    final rawHost = json['host'];
    final rawListeners = (json['listeners'] as List?) ?? const [];
    final rawQueue = (json['queue'] as List?) ?? const [];
    final rawPlayback = json['playback'];

    return RoomSnapshot(
      roomCode: (json['roomCode'] ?? '') as String,
      host: rawHost is Map
          ? PeerSummary.fromJson(Map<String, dynamic>.from(rawHost))
          : null,
      listeners: rawListeners
          .whereType<Map>()
          .map((e) => PeerSummary.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      queue: rawQueue
          .whereType<Map>()
          .map((e) => QueueItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      playback: rawPlayback is Map
          ? PlaybackState.fromJson(Map<String, dynamic>.from(rawPlayback))
          : const PlaybackState.empty(),
    );
  }
}

