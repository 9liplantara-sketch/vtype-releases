import { DurableObject } from "cloudflare:workers";
import { BudgetLedger, type LedgerState, type SnapshotInput } from "./budget-ledger";

interface BudgetEnv {
  LAB_API_BASE: string;
  FLUSH_SECRET?: string;
}

export class BudgetLedgerObject extends DurableObject<BudgetEnv> {
  ledger = new BudgetLedger();

  constructor(ctx: DurableObjectState, env: BudgetEnv) {
    super(ctx, env);
    this.ctx.blockConcurrencyWhile(async () => {
      const stored = await this.ctx.storage.get<LedgerState>("ledger");
      this.ledger = new BudgetLedger(stored ?? null);
    });
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const body = request.method === "POST" ? await request.json().catch(() => ({})) as Record<string, unknown> : {};
    try {
      if (request.method === "GET" && url.pathname === "/status") {
        this.ledger.expire();
        await this.persist();
        return json(this.ledger.status());
      }
      if (request.method === "POST" && url.pathname === "/snapshot") {
        this.ledger.applySnapshot(body as SnapshotInput);
        await this.persist();
        await this.schedule();
        return json({ ok: true, status: this.ledger.status() });
      }
      if (request.method === "GET" && url.pathname === "/permission") {
        const email = String(url.searchParams.get("email") || "");
        const ticketHash = String(url.searchParams.get("ticketHash") || "");
        const cachedEmail = ticketHash ? this.ledger.emailForTicket(ticketHash) : email;
        const user = cachedEmail ? this.ledger.permissionFresh(cachedEmail) : null;
        return json({
          fresh: Boolean(user),
          staleSnapshot: this.ledger.snapshotStale(),
          email: cachedEmail,
          user,
        });
      }
      if (request.method === "POST" && url.pathname === "/remember") {
        const email = String(body.email || "");
        const ticketHash = String(body.ticketHash || "");
        if (ticketHash && email) this.ledger.rememberTicket(ticketHash, email);
        if (body.user && typeof body.user === "object") {
          this.ledger.applySnapshot({ user: body.user as SnapshotInput["user"] });
        }
        await this.persist();
        return json({ ok: true });
      }
      if (request.method === "POST" && url.pathname === "/forget") {
        this.ledger.forgetEmail(String(body.email || ""));
        await this.persist();
        return json({ ok: true });
      }
      if (request.method === "POST" && url.pathname === "/reserveMany") {
        const result = this.ledger.reserveMany(String(body.email || ""), Array.isArray(body.items) ? body.items as Array<{ kind?: string; seconds?: number }> : []);
        await this.persist();
        await this.schedule();
        const status = result.status === "ok" ? 200 : result.status === "missing_items" ? 400 : result.status === "vtype_disabled" ? 403 : 429;
        return json(result, status);
      }
      if (request.method === "POST" && url.pathname === "/settle") {
        const result = this.ledger.settle({
          reservationId: String(body.reservationId || ""),
          email: String(body.email || ""),
          kind: String(body.kind || ""),
          audioSeconds: Number(body.audioSeconds || 0),
          billedSeconds: Number(body.billedSeconds || 0),
          inputTokens: Number(body.inputTokens || 0),
          outputTokens: Number(body.outputTokens || 0),
          estimatedUsd: Number(body.estimatedUsd || 0),
          provider: typeof body.provider === "string" ? body.provider : undefined,
          neurons: Number(body.neurons || 0),
        });
        await this.persist();
        await this.schedule();
        return json(result, result.ok ? 200 : 409);
      }
      if (request.method === "POST" && url.pathname === "/release") {
        const result = this.ledger.release(String(body.reservationId || ""), String(body.email || ""));
        await this.persist();
        return json(result, result.ok ? 200 : 409);
      }
      if (request.method === "POST" && url.pathname === "/flush") {
        const flushed = await this.flushNow();
        return json(flushed, flushed.ok ? 200 : 502);
      }
      return json({ error: "not_found" }, 404);
    } catch {
      return json({ error: "ledger_unavailable" }, 503);
    }
  }

  async alarm(): Promise<void> {
    this.ledger.expire();
    await this.flushNow();
    await this.persist();
    await this.schedule();
  }

  private async flushNow() {
    const batch = this.ledger.pendingFlush();
    if (!batch.length) {
      this.ledger.markFlushed([]);
      await this.persist();
      return { ok: true, flushed: 0, status: this.ledger.status() };
    }
    const secret = this.env.FLUSH_SECRET || "";
    const base = (this.env.LAB_API_BASE || "").replace(/\/$/, "");
    if (!secret || !base) {
      this.ledger.markFlushFailed("flush_unconfigured");
      await this.persist();
      return { ok: false, error: "flush_unconfigured", status: this.ledger.status() };
    }
    try {
      const response = await fetch(`${base}/api/vtype?action=ledgerFlush`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "X-VType-Flush-Secret": secret,
        },
        body: JSON.stringify({
          monthKey: batch[0]?.monthKey,
          events: batch.map((event) => ({
            eventId: event.eventId,
            email: event.email,
            kind: event.kind,
            audioSeconds: event.audioSeconds,
            billedSeconds: event.billedSeconds,
            inputTokens: event.inputTokens,
            outputTokens: event.outputTokens,
            estimatedUsd: event.estimatedUsd,
            monthKey: event.monthKey,
          })),
        }),
      });
      const payload = await response.json().catch(() => ({})) as { accepted?: string[]; error?: string };
      if (!response.ok) {
        this.ledger.markFlushFailed(payload.error || `flush_${response.status}`);
        await this.persist();
        return { ok: false, error: this.ledger.state.lastFlushError, status: this.ledger.status() };
      }
      const accepted = Array.isArray(payload.accepted) ? payload.accepted : batch.map((event) => event.eventId);
      this.ledger.markFlushed(accepted);
      await this.persist();
      return { ok: true, flushed: accepted.length, status: this.ledger.status() };
    } catch {
      this.ledger.markFlushFailed("flush_network");
      await this.persist();
      return { ok: false, error: "flush_network", status: this.ledger.status() };
    }
  }

  private async persist() {
    await this.ctx.storage.put("ledger", this.ledger.toJSON());
  }

  private async schedule() {
    const soon = this.ledger.pendingFlush().length ? Date.now() + 30_000 : Date.now() + 6 * 60 * 60 * 1000;
    await this.ctx.storage.setAlarm(soon);
  }
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}
