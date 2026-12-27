import test from "node:test";
import assert from "node:assert/strict";
import { balanceAlert, balanceLevel, readApiBalanceYuan, readBalanceYuan } from "../lib/balance.js";

test("balance levels use the three required strict bounds", () => {
  assert.equal(balanceLevel(0.5), 0);
  assert.equal(balanceLevel(0.499), 1);
  assert.equal(balanceLevel(0.2), 1);
  assert.equal(balanceLevel(0.199), 2);
  assert.equal(balanceLevel(0.1), 2);
  assert.equal(balanceLevel(0.099), 3);
  assert.equal(balanceLevel(0), 3);
  assert.equal(balanceLevel(Number.NaN), 0);
});

test("balance alerts carry the exact message, duration and flash flag", () => {
  const now = 10_000;
  assert.equal(balanceAlert(0, now), undefined);
  assert.deepEqual(balanceAlert(1, now, "a"), {
    id: "a", level: 1, message: "余额低于0.5元，去", startedAt: now, endsAt: now + 5_000,
    durationMs: 5_000, flash: false,
  });
  assert.deepEqual(balanceAlert(2, now, "b"), {
    id: "b", level: 2, message: "余额低于0.2元，去", startedAt: now, endsAt: now + 10_000,
    durationMs: 10_000, flash: false,
  });
  assert.deepEqual(balanceAlert(3, now, "c"), {
    id: "c", level: 3, message: "余额低于0.1元，去", startedAt: now, endsAt: now + 15_000,
    durationMs: 15_000, flash: true,
  });
});

test("CNY recharge and bonus wallets both count; foreign wallets do not", () => {
  assert.equal(readBalanceYuan({ status: "failed" }), null);
  assert.equal(readBalanceYuan(null), null);
  assert.equal(readBalanceYuan({ status: "ready", value: [], bonusWallets: [] }), 0);
  assert.equal(readBalanceYuan({
    status: "ready",
    value: [{ currency: "CNY", balance: "0.123" }, { currency: "USD", balance: "99" }],
    bonusWallets: [{ currency: "CNY", balance: "0.200" }],
  }), 0.32);
  assert.equal(readBalanceYuan({
    status: "ready",
    value: [{ currency: "USD", balance: "5" }],
    bonusWallets: [],
  }), null);
});

test("the official /user/balance payload sums CNY total_balance entries", () => {
  assert.equal(readApiBalanceYuan({
    is_available: true,
    balance_infos: [
      { currency: "CNY", total_balance: "4.86", granted_balance: "0.00", topped_up_balance: "4.86" },
      { currency: "USD", total_balance: "0.00", granted_balance: "0.00", topped_up_balance: "0.00" },
    ],
  }), 4.86);
  assert.equal(readApiBalanceYuan({ balance_infos: [
    { currency: "CNY", total_balance: "0.075" },
    { currency: "CNY", total_balance: "0.03" },
  ] }), 0.11);
  assert.equal(readApiBalanceYuan({ balance_infos: [{ currency: "USD", total_balance: "1" }] }), null);
  assert.equal(readApiBalanceYuan(null), null);
});
