/**
 * Realtime lab budget ledger. Durable Objects are the source of truth while a
 * dictation is reserved, settled, or released. Neon (or the local verification
 * store) only receives periodic settlement and remains the source for accounts,
 * permissions, manager caps, and monthly records.
 */

export const ASR_USD_PER_HOUR = 0.04;
export const FORMAT_RESERVE_USD = 0.01;
export const FORMAT_INPUT_USD_PER_MILLION = 0.33;
export const FORMAT_OUTPUT_USD_PER_MILLION = 0.71;
export const RESERVE_TTL_MS = 3 * 60 * 1000;
export const PERMISSION_TTL_MS = 60 * 1000;
export const SNAPSHOT_TTL_MS = 6 * 60 * 60 * 1000;
export const DEFAULT_GROQ_YEN_CAP = 700;
export const DEFAULT_INFRA_YEN = 100;
export const DEFAULT_TOTAL_YEN_CAP = 800;
export const DEFAULT_USD_JPY = 150;

export type LedgerKind = "transcribe" | "format";

export interface UserGate {
  email: string;
  vtypeEnabled: boolean;
  monthlyAudioSecondsLimit: number;
  usedSeconds: number;
  cachedAt: number;
}

export interface Reservation {
  id: string;
  email: string;
  kind: LedgerKind;
  reservedUsd: number;
  reservedSeconds: number;
  createdAt: number;
  expiresAt: number;
  status: "held" | "settled" | "released" | "expired";
}

export interface UsageEvent {
  eventId: string;
  reservationId: string;
  email: string;
  kind: LedgerKind;
  audioSeconds: number;
  billedSeconds: number;
  inputTokens: number;
  outputTokens: number;
  estimatedUsd: number;
  provider?: string;
  neurons?: number;
  monthKey: string;
  settledAt: number;
  flushed: boolean;
}

export interface LedgerState {
  monthKey: string;
  groqYenCap: number;
  infraReserveYen: number;
  totalOpsYenCap: number;
  usdJpy: number;
  spentUsd: number;
  reservedUsd: number;
  snapshotAt: number;
  lastFlushAt: number;
  lastFlushError: string;
  flushFailures: number;
  requestCount: number;
  rowReads: number;
  rowWrites: number;
  users: Record<string, UserGate>;
  tickets: Record<string, { email: string; expiresAt: number }>;
  reservations: Record<string, Reservation>;
  events: UsageEvent[];
  closedMonths: Record<string, { spentUsd: number; flushed: boolean }>;
}

export interface SnapshotInput {
  monthKey?: string;
  groqYenCap?: number;
  monthlyYenCap?: number;
  infraReserveYen?: number;
  totalOpsYenCap?: number;
  usdJpy?: number;
  spentUsd?: number;
  user?: {
    email: string;
    vtypeEnabled?: boolean;
    monthlyAudioSecondsLimit?: number;
    usedSeconds?: number;
  };
}

export function monthKey(now = Date.now()): string {
  const date = new Date(now);
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, "0")}`;
}

export function reservationUsd(kind: LedgerKind, seconds: number): number {
  if (kind === "format") return FORMAT_RESERVE_USD;
  return (Math.max(Number(seconds) || 0, 10) / 3600) * ASR_USD_PER_HOUR;
}

export function emptyState(now = Date.now()): LedgerState {
  return {
    monthKey: monthKey(now),
    groqYenCap: DEFAULT_GROQ_YEN_CAP,
    infraReserveYen: DEFAULT_INFRA_YEN,
    totalOpsYenCap: DEFAULT_TOTAL_YEN_CAP,
    usdJpy: DEFAULT_USD_JPY,
    spentUsd: 0,
    reservedUsd: 0,
    snapshotAt: 0,
    lastFlushAt: 0,
    lastFlushError: "",
    flushFailures: 0,
    requestCount: 0,
    rowReads: 0,
    rowWrites: 0,
    users: {},
    tickets: {},
    reservations: {},
    events: [],
    closedMonths: {},
  };
}

export class BudgetLedger {
  state: LedgerState;

  constructor(state?: LedgerState | null) {
    this.state = state ? structuredClone(state) : emptyState();
  }

  toJSON(): LedgerState {
    return structuredClone(this.state);
  }

  noteRequest(reads = 1, writes = 0) {
    this.state.requestCount += 1;
    this.state.rowReads += reads;
    this.state.rowWrites += writes;
  }

  rolloverIfNeeded(now = Date.now()) {
    const next = monthKey(now);
    if (this.state.monthKey === next) return false;
    this.expire(now);
    this.state.closedMonths[this.state.monthKey] = {
      spentUsd: this.state.spentUsd,
      flushed: this.unflushed(this.state.monthKey).length === 0,
    };
    this.state.monthKey = next;
    this.state.spentUsd = 0;
    this.state.reservedUsd = 0;
    this.state.snapshotAt = 0;
    for (const reservation of Object.values(this.state.reservations)) {
      if (reservation.status === "held") {
        reservation.status = "expired";
      }
    }
    this.noteRequest(1, 1);
    return true;
  }

  applySnapshot(input: SnapshotInput, now = Date.now()) {
    this.rolloverIfNeeded(now);
    const cap = Number(input.groqYenCap ?? input.monthlyYenCap);
    if (Number.isFinite(cap) && cap > 0) this.state.groqYenCap = cap;
    const infra = Number(input.infraReserveYen);
    if (Number.isFinite(infra) && infra >= 0) this.state.infraReserveYen = infra;
    const total = Number(input.totalOpsYenCap);
    if (Number.isFinite(total) && total > 0) this.state.totalOpsYenCap = total;
    const rate = Number(input.usdJpy);
    if (Number.isFinite(rate) && rate > 0) this.state.usdJpy = rate;
    if (input.monthKey && input.monthKey === this.state.monthKey && Number.isFinite(Number(input.spentUsd))) {
      const flushedSpent = this.state.events
        .filter((event) => event.monthKey === this.state.monthKey && event.flushed)
        .reduce((sum, event) => sum + event.estimatedUsd, 0);
      const unflushedSpent = this.unflushed(this.state.monthKey)
        .reduce((sum, event) => sum + event.estimatedUsd, 0);
      const remoteSpent = Math.max(0, Number(input.spentUsd));
      // Remote spent is the settled archive. Keep unflushed local usage on top
      // so a stale snapshot cannot reopen budget that Durable Objects already spent.
      this.state.spentUsd = Math.max(this.state.spentUsd, remoteSpent + unflushedSpent, flushedSpent + unflushedSpent);
    }
    if (input.user?.email) {
      this.cacheUser({
        email: input.user.email,
        vtypeEnabled: input.user.vtypeEnabled !== false,
        monthlyAudioSecondsLimit: Math.max(0, Number(input.user.monthlyAudioSecondsLimit || 0)),
        usedSeconds: Math.max(0, Number(input.user.usedSeconds || 0)),
        cachedAt: now,
      });
    }
    this.state.snapshotAt = now;
    this.noteRequest(1, 1);
  }

  cacheUser(user: UserGate) {
    this.state.users[user.email.toLowerCase()] = { ...user, email: user.email.toLowerCase() };
  }

  rememberTicket(ticketHash: string, email: string, now = Date.now()) {
    this.state.tickets[ticketHash] = { email: email.toLowerCase(), expiresAt: now + PERMISSION_TTL_MS };
  }

  emailForTicket(ticketHash: string, now = Date.now()): string | null {
    const row = this.state.tickets[ticketHash];
    if (!row || row.expiresAt <= now) return null;
    return row.email;
  }

  forgetEmail(email: string) {
    const normalized = email.toLowerCase();
    delete this.state.users[normalized];
    for (const [hash, row] of Object.entries(this.state.tickets)) {
      if (row.email === normalized) delete this.state.tickets[hash];
    }
  }

  permissionFresh(email: string, now = Date.now()): UserGate | null {
    const user = this.state.users[email.toLowerCase()];
    if (!user) return null;
    if (now - user.cachedAt > PERMISSION_TTL_MS) return null;
    return user;
  }

  snapshotStale(now = Date.now()): boolean {
    return !this.state.snapshotAt || now - this.state.snapshotAt > SNAPSHOT_TTL_MS;
  }

  expire(now = Date.now()): number {
    let released = 0;
    for (const reservation of Object.values(this.state.reservations)) {
      if (reservation.status === "held" && reservation.expiresAt <= now) {
        reservation.status = "expired";
        this.state.reservedUsd = Math.max(0, this.state.reservedUsd - reservation.reservedUsd);
        released += 1;
      }
    }
    if (released) this.noteRequest(1, released);
    return released;
  }

  reserveMany(email: string, items: Array<{ kind?: string; seconds?: number }>, now = Date.now()) {
    this.rolloverIfNeeded(now);
    this.expire(now);
    const normalized = email.toLowerCase();
    const user = this.state.users[normalized];
    if (!user || !user.vtypeEnabled) return { status: "vtype_disabled" as const };
    const prepared = (Array.isArray(items) ? items : []).slice(0, 2).map((item) => {
      const kind: LedgerKind = item.kind === "format" ? "format" : "transcribe";
      const seconds = Math.max(0, Number(item.seconds || 0));
      return { kind, seconds, usd: reservationUsd(kind, seconds) };
    });
    if (!prepared.length) return { status: "missing_items" as const };
    const seconds = prepared.reduce((sum, item) => sum + item.seconds, 0);
    const used = this.usedSeconds(normalized) + user.usedSeconds;
    if (user.monthlyAudioSecondsLimit > 0 && used + seconds > user.monthlyAudioSecondsLimit) {
      return { status: "user_limit" as const };
    }
    const totalUsd = prepared.reduce((sum, item) => sum + item.usd, 0);
    if ((this.state.spentUsd + this.state.reservedUsd + totalUsd) * this.state.usdJpy > this.state.groqYenCap) {
      return { status: "org_limit" as const };
    }
    const reservations = prepared.map((item) => {
      const reservation: Reservation = {
        id: crypto.randomUUID(),
        email: normalized,
        kind: item.kind,
        reservedUsd: item.usd,
        reservedSeconds: item.seconds,
        createdAt: now,
        expiresAt: now + RESERVE_TTL_MS,
        status: "held",
      };
      this.state.reservations[reservation.id] = reservation;
      this.state.reservedUsd += item.usd;
      return { kind: item.kind, reservationId: reservation.id, reservedUsd: item.usd };
    });
    this.noteRequest(2, reservations.length + 1);
    return { status: "ok" as const, reservations };
  }

  settle(input: {
    reservationId: string;
    email: string;
    kind?: string;
    audioSeconds?: number;
    billedSeconds?: number;
    inputTokens?: number;
    outputTokens?: number;
    estimatedUsd?: number;
    provider?: string;
    neurons?: number;
  }, now = Date.now()) {
    this.rolloverIfNeeded(now);
    this.expire(now);
    const reservation = this.state.reservations[input.reservationId];
    if (!reservation || reservation.email !== input.email.toLowerCase()) {
      return { ok: false, duplicate: false, reason: "missing" };
    }
    if (reservation.status === "settled") {
      return { ok: true, duplicate: true, reason: "already_settled" };
    }
    if (reservation.status !== "held") {
      return { ok: false, duplicate: false, reason: reservation.status };
    }
    reservation.status = "settled";
    this.state.reservedUsd = Math.max(0, this.state.reservedUsd - reservation.reservedUsd);
    const estimatedUsd = Math.max(0, Number(input.estimatedUsd || 0));
    this.state.spentUsd += estimatedUsd;
    const event: UsageEvent = {
      eventId: reservation.id,
      reservationId: reservation.id,
      email: reservation.email,
      kind: input.kind === "format" ? "format" : reservation.kind,
      audioSeconds: Math.max(0, Number(input.audioSeconds || 0)),
      billedSeconds: Math.max(0, Number(input.billedSeconds || 0)),
      inputTokens: Math.max(0, Number(input.inputTokens || 0)),
      outputTokens: Math.max(0, Number(input.outputTokens || 0)),
      estimatedUsd,
      provider: input.provider === "cloudflare" || input.provider === "groq" || input.provider === "apple"
        ? input.provider
        : reservation.kind === "format" ? "cloudflare" : "groq",
      neurons: Math.max(0, Number(input.neurons || 0)),
      monthKey: this.state.monthKey,
      settledAt: now,
      flushed: false,
    };
    this.state.events.push(event);
    const user = this.state.users[reservation.email];
    if (user && event.kind === "transcribe") user.usedSeconds += event.audioSeconds;
    this.noteRequest(1, 2);
    return { ok: true, duplicate: false, eventId: event.eventId };
  }

  release(reservationId: string, email: string, now = Date.now()) {
    this.rolloverIfNeeded(now);
    this.expire(now);
    const reservation = this.state.reservations[reservationId];
    if (!reservation || reservation.email !== email.toLowerCase()) {
      return { ok: false, duplicate: false };
    }
    if (reservation.status === "released" || reservation.status === "expired") {
      return { ok: true, duplicate: true };
    }
    if (reservation.status !== "held") {
      return { ok: false, duplicate: reservation.status === "settled" };
    }
    reservation.status = "released";
    this.state.reservedUsd = Math.max(0, this.state.reservedUsd - reservation.reservedUsd);
    this.noteRequest(1, 1);
    return { ok: true, duplicate: false };
  }

  unflushed(month = this.state.monthKey): UsageEvent[] {
    return this.state.events.filter((event) => !event.flushed && event.monthKey === month);
  }

  pendingFlush(limit = 100): UsageEvent[] {
    const previous = Object.keys(this.state.closedMonths).filter((key) => this.unflushed(key).length);
    const month = previous[0] || this.state.monthKey;
    return this.unflushed(month).slice(0, limit);
  }

  markFlushed(eventIds: string[], now = Date.now()) {
    const wanted = new Set(eventIds);
    for (const event of this.state.events) {
      if (wanted.has(event.eventId)) event.flushed = true;
    }
    for (const [month, closed] of Object.entries(this.state.closedMonths)) {
      closed.flushed = this.unflushed(month).length === 0;
    }
    this.state.lastFlushAt = now;
    this.state.lastFlushError = "";
    this.state.flushFailures = 0;
    this.noteRequest(1, eventIds.length);
  }

  markFlushFailed(error: string) {
    this.state.lastFlushError = String(error || "flush_failed").slice(0, 80);
    this.state.flushFailures += 1;
    this.noteRequest(0, 1);
  }

  usedSeconds(email: string): number {
    return this.state.events
      .filter((event) => event.email === email.toLowerCase() && event.monthKey === this.state.monthKey)
      .reduce((sum, event) => sum + event.audioSeconds, 0);
  }

  status() {
    const unflushed = this.state.events.filter((event) => !event.flushed).length;
    return {
      ledger: "durable-objects",
      monthKey: this.state.monthKey,
      groqYenCap: this.state.groqYenCap,
      infraReserveYen: this.state.infraReserveYen,
      totalOpsYenCap: this.state.totalOpsYenCap,
      usdJpy: this.state.usdJpy,
      spentUsd: this.state.spentUsd,
      reservedUsd: this.state.reservedUsd,
      spentYen: Math.round(this.state.spentUsd * this.state.usdJpy),
      reservedYen: Math.round(this.state.reservedUsd * this.state.usdJpy),
      unflushed,
      lastFlushAt: this.state.lastFlushAt,
      lastFlushError: this.state.lastFlushError,
      flushFailures: this.state.flushFailures,
      requestCount: this.state.requestCount,
      rowReads: this.state.rowReads,
      rowWrites: this.state.rowWrites,
      held: Object.values(this.state.reservations).filter((item) => item.status === "held").length,
      providers: this.providerUsage(),
    };
  }

  providerUsage() {
    const usage: Record<string, { requests: number; audioSeconds: number; inputTokens: number; outputTokens: number; neurons: number; estimatedUsd: number }> = {};
    for (const event of this.state.events) {
      if (event.monthKey !== this.state.monthKey) continue;
      const provider = event.provider || (event.kind === "format" ? "groq" : "groq");
      const key = `${provider}:${event.kind}`;
      const row = usage[key] ?? { requests: 0, audioSeconds: 0, inputTokens: 0, outputTokens: 0, neurons: 0, estimatedUsd: 0 };
      row.requests += 1;
      row.audioSeconds += event.audioSeconds;
      row.inputTokens += event.inputTokens;
      row.outputTokens += event.outputTokens;
      row.neurons += event.neurons || 0;
      row.estimatedUsd += event.estimatedUsd;
      usage[key] = row;
    }
    return usage;
  }
}
