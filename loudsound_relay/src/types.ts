export type PeerRole = "host" | "listener";
export type HostMode = "pc" | "mobile";
export type AudioStatus = "idle" | "streaming" | "capture_blocked" | "offline";

export interface Track {
  uri: string;
  id: string;
  title: string;
  artists: string;
  album: string;
  albumArtUrl: string | null;
  durationMs: number;
}

export interface QueueItem {
  itemId: string;
  track: Track;
  addedBy: string;
  addedAtMs: number;
}

export interface PlaybackState {
  nowPlaying: Track | null;
  isPlaying: boolean;
  progressMs: number;
  durationMs: number;
  hostMode: HostMode | null;
  audioStatus: AudioStatus;
  captureLevelDb: number | null;
  updatedAtMs: number;
}

export interface PeerSummary {
  peerId: string;
  name: string;
  role: PeerRole;
  hostMode: HostMode | null;
  joinedAtMs: number;
}

export interface IceServerConfig {
  urls: string | string[];
  username?: string;
  credential?: string;
}

export interface RoomSnapshot {
  roomCode: string;
  host: PeerSummary | null;
  listeners: PeerSummary[];
  queue: QueueItem[];
  playback: PlaybackState;
}

export interface Env {
  PARTY_ROOM: DurableObjectNamespace;
  ENABLE_DEFAULT_OPEN_RELAY?: string;
  TURN_URLS?: string;
  TURN_USERNAME?: string;
  TURN_CREDENTIAL?: string;
}

export function buildIceServers(env: Partial<Env>): IceServerConfig[] {
  const servers: IceServerConfig[] = [
    { urls: "stun:stun.cloudflare.com:3478" },
    { urls: "stun:stun.l.google.com:19302" },
    { urls: "stun:stun1.l.google.com:19302" },
  ];

  if (env.TURN_URLS && env.TURN_USERNAME && env.TURN_CREDENTIAL) {
    const urls = env.TURN_URLS.split(",")
      .map((u) => u.trim())
      .filter(Boolean);
    if (urls.length > 0) {
      servers.push({
        urls,
        username: env.TURN_USERNAME,
        credential: env.TURN_CREDENTIAL,
      });
    }
    return servers;
  }

  if (env.ENABLE_DEFAULT_OPEN_RELAY !== "false") {
    servers.push(
      {
        urls: "turn:openrelay.metered.ca:80",
        username: "openrelayproject",
        credential: "openrelayproject",
      },
      {
        urls: "turn:openrelay.metered.ca:443",
        username: "openrelayproject",
        credential: "openrelayproject",
      },
      {
        urls: "turn:openrelay.metered.ca:443?transport=tcp",
        username: "openrelayproject",
        credential: "openrelayproject",
      },
    );
  }

  return servers;
}

