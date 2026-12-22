import test from "node:test";
import assert from "node:assert/strict";
import { BudgetLedger, monthKey } from "../src/budget-ledger.ts";

function readyLedger(cap = 700) {
  const ledger = new BudgetLedger();
  ledger.applySnapshot({
    monthlyYenCap: cap,
    groqYenCap: cap,
    usdJpy: 100,
    spentUsd: 0,
    user: { email: "a@example.com", vtypeEnabled: true, monthlyAudioSecondsLimit: 0, usedSeconds: 0 },
  });
  ledger.cacheUser({
    email: "b@example.com",
    vtypeEnabled: true,
    monthlyAudioSecondsLimit: 0,
    usedSeconds: 0,
    cachedAt: Date.now(),
  });
  return ledger;
}

test("concurrent reservations cannot exceed the Groq cap", () => {
  const ledger = readyLedger(2);
  const first = ledger.reserveMany("a@example.com", [
    { kind: "transcribe", seconds: 10 },
    { kind: "format", seconds: 0 },
  ]);
  const second = ledger.reserveMany("b@example.com", [
    { kind: "transcribe", seconds: 10 },
    { kind: "format", seconds: 0 },
  ]);
  assert.equal(first.status, "ok");
  assert.equal(second.status, "org_limit");
  assert.equal(ledger.status().held, 2);
});

test("settle is idempotent and release returns unused budget", () => {
  const ledger = readyLedger();
  const reserved = ledger.reserveMany("a@example.com", [
    { kind: "transcribe", seconds: 12 },
    { kind: "format", seconds: 0 },
  ]);
  const asr = reserved.reservations[0].reservationId;
  const format = reserved.reservations[1].reservationId;
  const settled = ledger.settle({
    reservationId: asr,
    email: "a@example.com",
    kind: "transcribe",
    audioSeconds: 12,
    billedSeconds: 12,
    estimatedUsd: 0.01,
  });
  const again = ledger.settle({
    reservationId: asr,
    email: "a@example.com",
    kind: "transcribe",
    estimatedUsd: 0.01,
  });
  const released = ledger.release(format, "a@example.com");
  assert.equal(settled.ok, true);
  assert.equal(again.duplicate, true);
  assert.equal(released.ok, true);
  assert.equal(ledger.status().held, 0);
  assert.equal(ledger.status().spentUsd, 0.01);
  assert.equal(ledger.pendingFlush().length, 1);
});

test("expired reservations free the budget after a crash", () => {
  const ledger = readyLedger(2);
  const reserved = ledger.reserveMany("a@example.com", [{ kind: "format", seconds: 0 }], 1_000);
  assert.equal(reserved.status, "ok");
  const later = ledger.reserveMany("b@example.com", [{ kind: "format", seconds: 0 }], 1_000 + 4 * 60 * 1000);
  assert.equal(later.status, "ok");
});

test("disabled users are refused from the cached permission", () => {
  const ledger = readyLedger();
  ledger.cacheUser({
    email: "a@example.com",
    vtypeEnabled: false,
    monthlyAudioSecondsLimit: 0,
    usedSeconds: 0,
    cachedAt: Date.now(),
  });
  const result = ledger.reserveMany("a@example.com", [{ kind: "transcribe", seconds: 10 }]);
  assert.equal(result.status, "vtype_disabled");
});

test("month rollover keeps unflushed events and resets the live counter", () => {
  const ledger = readyLedger();
  const reserved = ledger.reserveMany("a@example.com", [{ kind: "transcribe", seconds: 10 }]);
  ledger.settle({
    reservationId: reserved.reservations[0].reservationId,
    email: "a@example.com",
    estimatedUsd: 0.02,
    audioSeconds: 10,
    billedSeconds: 10,
  });
  const nextMonth = Date.UTC(2027, 0, 1);
  ledger.rolloverIfNeeded(nextMonth);
  assert.equal(ledger.state.monthKey, monthKey(nextMonth));
  assert.equal(ledger.state.spentUsd, 0);
  assert.equal(ledger.pendingFlush()[0].estimatedUsd, 0.02);
});

test("flush failure keeps events for retry and success is idempotent", () => {
  const ledger = readyLedger();
  const reserved = ledger.reserveMany("a@example.com", [{ kind: "transcribe", seconds: 10 }]);
  ledger.settle({
    reservationId: reserved.reservations[0].reservationId,
    email: "a@example.com",
    estimatedUsd: 0.02,
  });
  ledger.markFlushFailed("flush_network");
  assert.equal(ledger.pendingFlush().length, 1);
  const ids = ledger.pendingFlush().map((event) => event.eventId);
  ledger.markFlushed(ids);
  ledger.markFlushed(ids);
  assert.equal(ledger.pendingFlush().length, 0);
  assert.equal(ledger.status().lastFlushError, "");
});

test("a stale remote snapshot cannot reopen budget already spent locally", () => {
  const ledger = readyLedger();
  const reserved = ledger.reserveMany("a@example.com", [{ kind: "transcribe", seconds: 10 }]);
  ledger.settle({
    reservationId: reserved.reservations[0].reservationId,
    email: "a@example.com",
    estimatedUsd: 0.05,
  });
  ledger.applySnapshot({ spentUsd: 0, monthlyYenCap: 700, usdJpy: 100 });
  assert.equal(ledger.state.spentUsd, 0.05);
});
