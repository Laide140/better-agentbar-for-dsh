/** Small, local files shared with the native Touch Bar companion. */
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { randomBytes } from "node:crypto";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

export function dshHome() {
  return process.env.DSH_HOME || join(homedir(), ".dsh");
}

export function defaultDataDir() {
  return process.env.DSH_AGENTBAR_DIR || join(dshHome(), "agentbar-touchbar");
}

export function runtimePath(dir) {
  return join(dir, "runtime.json");
}

export function statusPath(dir) {
  return join(dir, "status.json");
}

function readJson(path) {
  try {
    return JSON.parse(readFileSync(path, "utf8"));
  } catch {
    return undefined;
  }
}

/** Reuse the token so an already-running companion keeps working across Host reloads. */
export function loadOrCreateToken(dir) {
  const existing = readJson(runtimePath(dir));
  if (typeof existing?.token === "string" && existing.token.length >= 16) return existing.token;
  return randomBytes(24).toString("hex");
}

export function writePrivateJson(path, value) {
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const temporary = path + ".tmp-" + process.pid;
  writeFileSync(temporary, JSON.stringify(value, null, 2) + "\n", { encoding: "utf8", mode: 0o600 });
  renameSync(temporary, path);
  try {
    chmodSync(path, 0o600);
  } catch {
    /* best effort on filesystems without POSIX modes */
  }
}

export function writeRuntime(dir, value) {
  writePrivateJson(runtimePath(dir), value);
}

export function writeStatus(dir, value) {
  writePrivateJson(statusPath(dir), value);
}

export function runtimeExists(dir) {
  return existsSync(runtimePath(dir));
}
