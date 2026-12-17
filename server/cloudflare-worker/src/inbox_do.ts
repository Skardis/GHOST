import { DurableObject } from 'cloudflare:workers';
import { Env, MAX_WS_TEXT_BYTES, PresenceStatus } from './types';

interface InboxAttachment {
  connId: string;
  userId: string;
  hosting: boolean;
  dongleName: string | null;
}

export class InboxHub extends DurableObject<Env> {
  private async broadcastPresence(
    userId: string,
    status: PresenceStatus,
  ): Promise<void> {
    if (!userId) return;
    try {
      const { results } = await this.env.DB.prepare(
        `SELECT requester_id, addressee_id
         FROM friendships
         WHERE status = 'accepted' AND (requester_id = ?1 OR addressee_id = ?1)`,
      )
        .bind(userId)
        .all<{ requester_id: string; addressee_id: string }>();

      const payload = JSON.stringify({
        t: 'presence_update',
        userId,
        online: status.online,
        hosting: status.hosting,
        hostingDongleName: status.hostingDongleName,
      });

      await Promise.all(
        results.map((row) => {
          const peerId =
            row.requester_id === userId ? row.addressee_id : row.requester_id;
          const id = this.env.INBOX_HUB.idFromName(peerId);
          return this.env.INBOX_HUB.get(id)
            .fetch('https://do.internal/notify', {
              method: 'POST',
              body: payload,
            })
            .catch(() => {});
        }),
      );
    } catch {
      // ignore fan-out errors
    }
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);

    if (request.headers.get('Upgrade') === 'websocket') {
      const userId = url.searchParams.get('userId')?.trim() ?? '';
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
        userId,
        hosting: false,
        dongleName: null,
      };
      this.ctx.acceptWebSocket(server, ['inbox']);
      server.serializeAttachment(attachment);
      this.ctx.waitUntil(
        this.broadcastPresence(userId, {
          online: true,
          hosting: false,
          hostingDongleName: null,
        }),
      );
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
        userId: '',
        hosting: false,
        dongleName: null,
      };
      const dongleName = hosting && rawDongle.length > 0 ? rawDongle : null;
      const next: InboxAttachment = {
        connId: prev.connId,
        userId: prev.userId,
        hosting,
        dongleName,
      };
      ws.serializeAttachment(next);
      this.ctx.waitUntil(
        this.broadcastPresence(prev.userId, {
          online: true,
          hosting,
          hostingDongleName: dongleName,
        }),
      );
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const att = ws.deserializeAttachment() as InboxAttachment | null;
    const remaining = this.ctx.getWebSockets('inbox').filter((s) => s !== ws);
    if (att?.userId && remaining.length === 0) {
      this.ctx.waitUntil(
        this.broadcastPresence(att.userId, {
          online: false,
          hosting: false,
          hostingDongleName: null,
        }),
      );
    }
    try {
      ws.close(code, reason);
    } catch {
      // ignore
    }
  }
}
