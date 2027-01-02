import { DurableObject } from 'cloudflare:workers';
import { DevicePresence, Env, InboxStatusResponse, MAX_WS_TEXT_BYTES, PresenceStatus } from './types';

interface InboxAttachment {
  connId: string;
  userId: string;
  deviceId: string;
  hosting: boolean;
  dongleName: string | null;
  directInputReady: boolean;
}

export class InboxHub extends DurableObject<Env> {
  private computeAggregateStatus(excludeWs?: WebSocket): InboxStatusResponse {
    const devices: Record<string, DevicePresence> = {};
    let anyHosting = false;
    let firstDongleName: string | null = null;

    for (const ws of this.ctx.getWebSockets('inbox')) {
      if (excludeWs && ws === excludeWs) continue;
      const att = (ws.deserializeAttachment() as InboxAttachment | null) ?? null;
      const deviceId = att?.deviceId || 'legacy';
      const hosting = att?.hosting ?? false;
      const dongleName = hosting ? (att?.dongleName ?? null) : null;
      const directInputReady = att?.directInputReady ?? false;

      devices[deviceId] = {
        deviceId,
        online: true,
        hosting,
        dongleName,
        directInputReady,
      };

      if (hosting) {
        anyHosting = true;
        if (!firstDongleName && dongleName) {
          firstDongleName = dongleName;
        }
      }
    }

    return {
      online: Object.keys(devices).length > 0,
      hosting: anyHosting,
      hostingDongleName: firstDongleName,
      devices,
    };
  }

  private broadcastToOwnDevices(payload: unknown, excludeConnId?: string): void {
    const encoded = typeof payload === 'string' ? payload : JSON.stringify(payload);
    for (const ws of this.ctx.getWebSockets('inbox')) {
      if (excludeConnId) {
        const att = (ws.deserializeAttachment() as InboxAttachment | null) ?? null;
        if (att?.connId === excludeConnId) continue;
      }
      try {
        ws.send(encoded);
      } catch {
        // ignore closed socket
      }
    }
  }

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
      const deviceId = url.searchParams.get('deviceId')?.trim() || 'legacy';
      const pair = new WebSocketPair();
      const [client, server] = Object.values(pair);

      // Replace only older inbox sockets for the same deviceId.
      for (const oldWs of this.ctx.getWebSockets('inbox')) {
        const oldAtt = (oldWs.deserializeAttachment() as InboxAttachment | null) ?? null;
        if ((oldAtt?.deviceId || 'legacy') === deviceId) {
          try {
            oldWs.close(1000, 'Superseded by new connection');
          } catch {
            // ignore
          }
        }
      }

      const connId = crypto.randomUUID();
      const attachment: InboxAttachment = {
        connId,
        userId,
        deviceId,
        hosting: false,
        dongleName: null,
        directInputReady: false,
      };
      this.ctx.acceptWebSocket(server, ['inbox']);
      server.serializeAttachment(attachment);

      const agg = this.computeAggregateStatus();
      this.broadcastToOwnDevices(
        {
          t: 'device_presence_update',
          deviceId,
          online: true,
          hosting: false,
          dongleName: null,
          directInputReady: false,
        },
        connId,
      );
      this.ctx.waitUntil(
        this.broadcastPresence(userId, {
          online: agg.online,
          hosting: agg.hosting,
          hostingDongleName: agg.hostingDongleName,
        }),
      );
      return new Response(null, { status: 101, webSocket: client });
    }

    if (url.pathname === '/status' && request.method === 'GET') {
      return Response.json(this.computeAggregateStatus());
    }

    if (url.pathname === '/notify' && request.method === 'POST') {
      const targetDeviceId = url.searchParams.get('targetDeviceId')?.trim() ?? '';
      const body = await request.text();
      let delivered = 0;
      for (const ws of this.ctx.getWebSockets('inbox')) {
        if (targetDeviceId) {
          const att = (ws.deserializeAttachment() as InboxAttachment | null) ?? null;
          if ((att?.deviceId || 'legacy') !== targetDeviceId) continue;
        }
        try {
          ws.send(body);
          delivered += 1;
        } catch {
          // ignore closed socket
        }
      }
      return Response.json({ ok: true, delivered });
    }

    if (url.pathname === '/disconnect-device' && request.method === 'POST') {
      const targetDeviceId = url.searchParams.get('targetDeviceId')?.trim() ?? '';
      let closed = 0;
      if (targetDeviceId) {
        for (const ws of this.ctx.getWebSockets('inbox')) {
          const att = (ws.deserializeAttachment() as InboxAttachment | null) ?? null;
          if ((att?.deviceId || 'legacy') === targetDeviceId) {
            try {
              ws.close(4001, 'Device removed');
              closed += 1;
            } catch {
              // ignore
            }
          }
        }
      }
      return Response.json({ ok: true, closed });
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
      const directInputReady = Boolean(parsed.directInputReady);
      const rawDongle = typeof parsed.dongleName === 'string' ? parsed.dongleName.trim() : '';
      const prev = (ws.deserializeAttachment() as InboxAttachment | null) ?? {
        connId: crypto.randomUUID(),
        userId: '',
        deviceId: 'legacy',
        hosting: false,
        dongleName: null,
        directInputReady: false,
      };
      const dongleName = hosting && rawDongle.length > 0 ? rawDongle : null;
      const next: InboxAttachment = {
        connId: prev.connId,
        userId: prev.userId,
        deviceId: prev.deviceId || 'legacy',
        hosting,
        dongleName,
        directInputReady,
      };
      ws.serializeAttachment(next);

      this.broadcastToOwnDevices(
        {
          t: 'device_presence_update',
          deviceId: next.deviceId,
          online: true,
          hosting,
          dongleName,
          directInputReady,
        },
        next.connId,
      );

      const agg = this.computeAggregateStatus();
      this.ctx.waitUntil(
        this.broadcastPresence(prev.userId, {
          online: agg.online,
          hosting: agg.hosting,
          hostingDongleName: agg.hostingDongleName,
        }),
      );
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    const att = ws.deserializeAttachment() as InboxAttachment | null;
    const deviceId = att?.deviceId || 'legacy';
    const remaining = this.ctx.getWebSockets('inbox').filter((s) => s !== ws);
    const sameDeviceStillOpen = remaining.some((s) => {
      const otherAtt = (s.deserializeAttachment() as InboxAttachment | null) ?? null;
      return (otherAtt?.deviceId || 'legacy') === deviceId;
    });

    if (att?.userId) {
      if (!sameDeviceStillOpen) {
        this.broadcastToOwnDevices(
          {
            t: 'device_presence_update',
            deviceId,
            online: false,
            hosting: false,
            dongleName: null,
            directInputReady: false,
          },
          att.connId,
        );
      }
      const agg = this.computeAggregateStatus(ws);
      this.ctx.waitUntil(
        this.broadcastPresence(att.userId, {
          online: agg.online,
          hosting: agg.hosting,
          hostingDongleName: agg.hostingDongleName,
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
