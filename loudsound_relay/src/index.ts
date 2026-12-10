import { PartyRoom } from "./party_room";
import { buildIceServers, Env } from "./types";

export { PartyRoom };

function corsHeaders(): Record<string, string> {
  return {
    "access-control-allow-origin": "*",
    "access-control-allow-methods": "GET, OPTIONS",
    "access-control-allow-headers": "content-type",
  };
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders() });
    }

    const url = new URL(request.url);

    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response(
        JSON.stringify({
          ok: true,
          service: "loudsound-relay",
          version: "1.0.0",
        }),
        {
          headers: {
            "content-type": "application/json",
            ...corsHeaders(),
          },
        },
      );
    }

    if (url.pathname === "/ice") {
      return new Response(
        JSON.stringify({
          iceServers: buildIceServers(env),
        }),
        {
          headers: {
            "content-type": "application/json",
            ...corsHeaders(),
          },
        },
      );
    }

    const wsMatch = url.pathname.match(/^\/ws\/([A-Za-z0-9_-]{3,24})$/);
    if (wsMatch) {
      const roomCode = wsMatch[1].toUpperCase();
      const id = env.PARTY_ROOM.idFromName(roomCode);
      const stub = env.PARTY_ROOM.get(id);

      const forwardUrl = new URL(request.url);
      forwardUrl.searchParams.set("roomCode", roomCode);
      return stub.fetch(new Request(forwardUrl.toString(), request));
    }

    return new Response(
      JSON.stringify({ error: "Not found. Use /health, /ice, or /ws/<roomCode>." }),
      {
        status: 404,
        headers: {
          "content-type": "application/json",
          ...corsHeaders(),
        },
      },
    );
  },
};

