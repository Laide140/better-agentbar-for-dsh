/** DeepSeek API balance thresholds and the full-bar warning document. */
import { randomUUID } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";

export const BALANCE_THRESHOLDS = [
  { level: 3, below: 0.1, durationMs: 15_000, flash: true, message: "余额低于0.1元，去" },
  { level: 2, below: 0.2, durationMs: 10_000, flash: false, message: "余额低于0.2元，去" },
  { level: 1, below: 0.5, durationMs: 5_000, flash: false, message: "余额低于0.5元，去" },
];

export function balanceLevel(yuan) {
  if (typeof yuan !== "number" || !Number.isFinite(yuan)) return 0;
  for (const threshold of BALANCE_THRESHOLDS) {
    if (yuan < threshold.below) return threshold.level;
  }
  return 0;
}

export function balanceAlert(level, startedAt = Date.now(), id = randomUUID()) {
  const threshold = BALANCE_THRESHOLDS.find((item) => item.level === level && level > 0);
  if (threshold === undefined) return undefined;
  return {
    id,
    level,
    message: threshold.message,
    startedAt,
    endsAt: startedAt + threshold.durationMs,
    durationMs: threshold.durationMs,
    flash: threshold.flash,
  };
}

/**
 * The DSH account service returns recharge wallets in `value` and bonus wallets
 * separately. Both are spendable CNY balance for this warning. Foreign-currency
 * wallets are not mixed into a yuan threshold.
 */
export function readBalanceYuan(balance) {
  if (balance === null || balance === undefined || balance.status !== "ready") return null;
  const wallets = [
    ...(Array.isArray(balance.value) ? balance.value : []),
    ...(Array.isArray(balance.bonusWallets) ? balance.bonusWallets : []),
  ];
  let total = 0;
  let sawCny = false;
  for (const wallet of wallets) {
    if (wallet?.currency !== "CNY") continue;
    const value = Number(wallet.balance);
    if (!Number.isFinite(value)) continue;
    total += value;
    sawCny = true;
  }
  // A ready result with no wallets at all means an empty balance. A result with
  // only foreign wallets is not comparable to the requested yuan thresholds.
  if (!sawCny && wallets.length > 0) return null;
  return Math.round(total * 100) / 100;
}

/** Official DeepSeek API /user/balance response, CNY total_balance entries only. */
export function readApiBalanceYuan(payload) {
  if (payload === null || typeof payload !== "object") return null;
  const infos = Array.isArray(payload.balance_infos)
    ? payload.balance_infos
    : Array.isArray(payload.balanceInfos) ? payload.balanceInfos : [];
  let total = 0;
  let sawCny = false;
  for (const info of infos) {
    if (info?.currency !== "CNY") continue;
    const value = Number(info.total_balance ?? info.totalBalance);
    if (!Number.isFinite(value)) continue;
    total += value;
    sawCny = true;
  }
  if (!sawCny && infos.length > 0) return null;
  return Math.round(total * 100) / 100;
}

/** Prefer an explicit env key, then the private key file in the plugin data dir. */
export function readDeepSeekApiKey(dataDir) {
  const fromEnv = process.env.DEEPSEEK_API_KEY;
  if (typeof fromEnv === "string" && fromEnv.trim() !== "") return fromEnv.trim();
  const file = join(dataDir, "deepseek-api-key");
  if (!existsSync(file)) return undefined;
  try {
    const key = readFileSync(file, "utf8").trim();
    return key === "" ? undefined : key;
  } catch {
    return undefined;
  }
}
