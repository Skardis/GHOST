import { DurableObject } from 'cloudflare:workers';
import { Env, MAX_WS_TEXT_BYTES, PresenceStatus } from './types';

interface InboxAttachment {
  connId: string;
  hosting: boolean;
  dongleName: string | null;
}

export class InboxHub extends DurableObject<Env> {
  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);

    if (request.headers.get('Upgrade') === 'websocket') {
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair);

      // Replace any older inbox socket for this user
      for (const oldWs of this.ctx.getWebSockets('inbox')) {
        try {
          oldWs.close(1000, 'Superseded by new connection');
        } catch {
          // ignore
        }
      }

      const attachment: InboxAttachment = {
        connId: crypto.randomUUID(),
        hosting: false,
        dongleName: null,
      };
      this.ctx.acceptWebSocket(server, ['inbox']);
      server.serializeAttachment(attachment);
      return new Response(null, { status: 101, webSocket: client });
    }

    if (url.pathname === '/status' && request.method === 'GET') {
      const sockets = this.ctx.getWebSockets('inbox');
      let status: PresenceStatus = {
        online: false,
        hosting: false,
        hostingDongleName: null,
      };
      for (const ws of sockets) {
        const att = (ws.deserializeAttachment() as InboxAttachment | null) ?? null;
        status = {
          online: true,
          hosting: att?.hosting ?? false,
          hostingDongleName: att?.hosting ? att.dongleName : null,
        };
      }
      return Response.json(status);
    }

    if (url.pathname === '/notify' && request.method === 'POST') {
      const body = await request.text();
      for (const ws of this.ctx.getWebSockets('inbox')) {
        try {
          ws.send(body);
        } catch {
          // ignore closed socket
        }
      }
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

    if (parsed.t === 'ping') {
      ws.send(JSON.stringify({ t: 'pong' }));
      return;
    }

    if (parsed.t === 'presence') {
      const hosting = Boolean(parsed.hosting);
      const rawDongle = typeof parsed.dongleName === 'string' ? parsed.dongleName.trim() : '';
      const prev = (ws.deserializeAttachment() as InboxAttachment | null) ?? {
        connId: crypto.randomUUID(),
        hosting: false,
        dongleName: null,
      };
      const next: InboxAttachment = {
        connId: prev.connId,
        hosting,
        dongleName: hosting && rawDongle.length > 0 ? rawDongle : null,
      };
      ws.serializeAttachment(next);
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    try {
      ws.close(code, reason);
    } catch {
      // ignore
    }
  }
}
