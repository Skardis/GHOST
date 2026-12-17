import { DurableObject } from 'cloudflare:workers';
import { Env, MAX_WS_TEXT_BYTES } from './types';

interface RoleAttachment {
  role: 'host' | 'client';
}

export class SessionRelay extends DurableObject<Env> {
  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);

    if (request.headers.get('Upgrade') === 'websocket') {
      const role = url.searchParams.get('role') === 'host' ? 'host' : 'client';
      const opposite = role === 'host' ? 'client' : 'host';

      const pair = new WebSocketPair();
      const [clientWs, serverWs] = Object.values(pair);

      // Replace existing socket for the same role if any
      for (const oldWs of this.ctx.getWebSockets(role)) {
        try {
          oldWs.close(1000, 'Replaced');
        } catch {
          // ignore
        }
      }

      this.ctx.acceptWebSocket(serverWs, [role]);
      serverWs.serializeAttachment({ role } satisfies RoleAttachment);

      const oppSockets = this.ctx.getWebSockets(opposite);
      if (oppSockets.length > 0) {
        const joinedMsg = JSON.stringify({ t: 'peer_joined', role });
        for (const opp of oppSockets) {
          try {
            opp.send(joinedMsg);
          } catch {
            // ignore
          }
        }
        try {
          serverWs.send(JSON.stringify({ t: 'peer_joined', role: opposite }));
        } catch {
          // ignore
        }
      }

      // Replay buffered e2ee_hello from opposite side if already sent
      const bufferedKey = opposite === 'host' ? 'hello_host' : 'hello_client';
      const buffered = await this.ctx.storage.get<string>(bufferedKey);
      if (buffered) {
        try {
          serverWs.send(buffered);
        } catch {
          // ignore
        }
      }

      return new Response(null, { status: 101, webSocket: clientWs });
    }

    if (url.pathname === '/notify-host' && request.method === 'POST') {
      const body = await request.text();
      for (const ws of this.ctx.getWebSockets('host')) {
        try {
          ws.send(body);
        } catch {
          // ignore
        }
      }
      return Response.json({ ok: true });
    }

    if (url.pathname === '/revoke' && request.method === 'POST') {
      const body = await request.text();
      for (const ws of this.ctx.getWebSockets()) {
        try {
          ws.send(body);
          ws.close(1000, 'Session revoked');
        } catch {
          // ignore
        }
      }
      await this.ctx.storage.deleteAll();
      return Response.json({ ok: true });
    }

    return new Response('Not found', { status: 404 });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== 'string' || message.length > MAX_WS_TEXT_BYTES) return;
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(message) as Record<string, unknown>;
    } catch {
      return;
    }

    const t = typeof parsed.t === 'string' ? parsed.t : '';
    if (t === 'ping') {
      ws.send(JSON.stringify({ t: 'pong' }));
      return;
    }
    if (t !== 'e2ee_hello' && t !== 'e2ee_frame' && t !== 'rtc_signal') {
      return;
    }

    const att = ws.deserializeAttachment() as RoleAttachment | null;
    const role = att?.role ?? 'client';
    const opposite = role === 'host' ? 'client' : 'host';

    if (t === 'e2ee_hello') {
      await this.ctx.storage.put(role === 'host' ? 'hello_host' : 'hello_client', message);
    }

    for (const opp of this.ctx.getWebSockets(opposite)) {
      try {
        opp.send(message);
      } catch {
        // ignore
      }
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const att = ws.deserializeAttachment() as RoleAttachment | null;
    const role = att?.role;
    if (role) {
      const opposite = role === 'host' ? 'client' : 'host';
      const msg = JSON.stringify({ t: 'peer_left', role });
      for (const opp of this.ctx.getWebSockets(opposite)) {
        try {
          opp.send(msg);
        } catch {
          // ignore
        }
      }
    }
    try {
      ws.close(code, reason);
    } catch {
      // ignore
    }
  }
}
