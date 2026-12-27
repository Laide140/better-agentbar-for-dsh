/**
 * AgentBar for DeepSeek Harness — Host half.
 *
 * Publishes the tiny status document consumed by the native system-modal Touch
 * Bar companion and exposes local endpoints for its Stop/Send/Approve/Answer
 * buttons.  The browser half owns the active Session and composer observation.
 */
import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { attachHttp } from "./lib/http.js";
import { Board, conversationSnapshotFromEvents } from "./lib/board.js";
import {
  readApiBalanceYuan,
  readBalanceYuan,
  readDeepSeekApiKey,
} from "./lib/balance.js";
import {
  defaultDataDir,
  dshHome,
  loadOrCreateToken,
  statusPath,
  writeRuntime,
  writeStatus,
} from "./lib/store.js";

export const name = "agentbar-touchbar";
export const inject = ["sessions", "agents", "webServer", "approval", "userQuestions"];

const VERSION = "1.0.0";
const PACKAGE_ROOT = dirname(fileURLToPath(import.meta.url));

function startNativeCompanion(ctx, config) {
  if (process.platform !== "darwin") return () => {};
  if (config?.launchApp === false || process.env.DSH_AGENTBAR_NO_LAUNCH === "1") return () => {};

  const executable = join(PACKAGE_ROOT, "native", "AgentBar.app", "Contents", "MacOS", "agentbar");
  if (!existsSync(executable)) {
    console.warn("[agentbar-touchbar] native app not built at " + executable);
    return () => {};
  }

  let child;
  try {
    child = spawn(executable, [], {
      cwd: PACKAGE_ROOT,
      env: { ...process.env },
      stdio: "ignore",
    });
    child.on("error", (error) => {
      console.warn("[agentbar-touchbar] could not launch native app: " + String(error?.message ?? error));
    });
    child.on("exit", () => {
      child = undefined;
    });
    console.log("[agentbar-touchbar] native companion launched (pid " + String(child.pid ?? "?") + ")");
  } catch (error) {
    console.warn("[agentbar-touchbar] native app launch failed: " + String(error?.message ?? error));
    return () => {};
  }
  return () => {
    if (child !== undefined && child.exitCode === null && !child.killed) child.kill("SIGTERM");
  };
}

export function apply(ctx, config = {}) {
  const dataDir = typeof config.dataDir === "string" && config.dataDir !== ""
    ? config.dataDir
    : defaultDataDir();
  const token = loadOrCreateToken(dataDir);
  const origin = ctx.webServer.getOrigin().replace(/\/$/u, "");
  const board = new Board(ctx);
  try {
    // Carry the last successful reading across plugin reloads so a top-up that
    // happened while the plugin was reloading still produces the green notice.
    const previous = JSON.parse(readFileSync(statusPath(dataDir), "utf8"));
    board.seedBalance(previous?.balance);
  } catch {
    /* no previous status yet */
  }
  const writeRuntimeFile = () => writeRuntime(dataDir, {
    schemaVersion: 1,
    origin,
    token,
    pid: process.pid,
    writtenAt: Date.now(),
    home: dshHome(),
    profile: process.env.DSH_PROFILE ?? "",
    plugin: { name, version: VERSION },
    appBundleId: "com.deepseek.dsh",
  });
  writeRuntimeFile();

  let queuedWrite;
  const writeNow = () => {
    try {
      writeStatus(dataDir, board.snapshot());
    } catch (error) {
      console.warn("[agentbar-touchbar] status write failed: " + String(error?.message ?? error));
    }
  };
  const scheduleWrite = () => {
    if (queuedWrite !== undefined) return;
    queuedWrite = setTimeout(() => {
      queuedWrite = undefined;
      writeNow();
    }, 80);
  };

  writeNow();
  ctx.effect(() => board.subscribe(scheduleWrite), "agentbar-touchbar: status subscription");
  ctx.effect(() => () => {
    if (queuedWrite !== undefined) clearTimeout(queuedWrite);
    queuedWrite = undefined;
  }, "agentbar-touchbar: pending status write");

  ctx.effect(() => attachHttp(ctx, board, token, () => origin), "agentbar-touchbar: http");
  ctx.effect(() => ctx.on("session/created", (session) => {
    board.seed(session.id);
    board.touch();
  }), "agentbar-touchbar: session-created");
  ctx.effect(() => ctx.on("session/disposed", (session) => board.forget(session.id)), "agentbar-touchbar: session-disposed");
  ctx.effect(() => ctx.on("session/event", (session, event) => board.onSessionEvent(session, event)), "agentbar-touchbar: session-events");
  ctx.effect(() => ctx.on("agent/assistant-stream", (payload) => board.onAssistantStream(payload)), "agentbar-touchbar: assistant-stream");
  ctx.effect(() => ctx.on("agent/status", () => board.touch()), "agentbar-touchbar: agent-status");
  ctx.effect(() => ctx.on("agent/error", ({ agent, error }) => {
    board.onAgentError(agent?.id ?? agent?.session?.id, error);
  }), "agentbar-touchbar: agent-error");
  ctx.effect(() => ctx.on("approval/request", (request, next) => board.holdApproval(request, next), { prepend: true }), "agentbar-touchbar: approvals");
  ctx.effect(() => ctx.on("user-questions/request", (request, next) => board.holdAsk(request, next), { prepend: true }), "agentbar-touchbar: questions");

  const conversationLimit = Number.isFinite(config.conversationLimit) && config.conversationLimit >= 2
    ? Math.min(12, Math.floor(config.conversationLimit))
    : 6;
  ctx.effect(() => {
    let stopped = false;
    let refreshing = false;
    const loaded = new Set();
    const refresh = async () => {
      if (stopped || refreshing) return;
      refreshing = true;
      try {
        const query = ctx.get?.("sessionQuery");
        let records;
        if (query && typeof query.listSessions === "function") {
          records = await query.listSessions();
        } else {
          records = (ctx.sessions?.list?.() ?? []).map((session) => ({
            header: session.header,
            live: true,
            persisted: true,
          }));
        }
        if (stopped) return;
        const normal = (records ?? []).filter((record) => {
          const header = record?.header;
          return header !== undefined && typeof header.id === "string" && header.origin !== "subagent";
        });
        if (normal.length === 0) return;

        normal.sort((a, b) => (b.header.createdAt ?? 0) - (a.header.createdAt ?? 0));
        const activeId = board.activeClient()?.sessionId;
        const activeRecord = activeId === undefined
          ? undefined
          : normal.find((record) => record.header.id === activeId);
        const activeCwd = activeRecord?.header.cwd ?? ctx.sessions?.get?.(activeId)?.header?.cwd;
        // Stay inside the active workspace (same cwd). Conversations from other
        // projects are never pulled into this label's left/right carousel.
        const peers = typeof activeCwd === "string" && activeCwd.trim() !== ""
          ? normal.filter((record) => record.header.cwd === activeCwd)
          : normal;
        if (peers.length === 0) return;

        // Newest-by-creation plus the active conversation, presented oldest ->
        // newest so left reaches a newer conversation and right an older one.
        const selected = peers.slice(0, Math.max(1, conversationLimit - 1));
        if (activeId !== undefined && !selected.some((record) => record.header.id === activeId)) {
          const current = peers.find((record) => record.header.id === activeId)
            ?? normal.find((record) => record.header.id === activeId);
          if (current !== undefined) selected.push(current);
        }
        selected.sort((a, b) => (a.header.createdAt ?? 0) - (b.header.createdAt ?? 0));
        board.setConversationOrder(selected.map((record) => record.header.id));

        for (const record of selected) {
          if (stopped) return;
          const id = record.header.id;
          if (record.live) {
            board.seed(id);
            continue;
          }
          if (loaded.has(id) || !query || typeof query.readSession !== "function") continue;
          try {
            const snapshot = await query.readSession(id);
            if (stopped) return;
            board.setConversationHistory(id, conversationSnapshotFromEvents(snapshot?.events));
            loaded.add(id);
          } catch {
            /* transient read failure; try again on the next refresh */
          }
        }
      } catch {
        /* sessionQuery is optional */
      } finally {
        refreshing = false;
      }
    };
    void refresh();
    const timer = setInterval(() => void refresh(), 20_000);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, "agentbar-touchbar: conversation carousel");

  const balancePollMs = Number.isFinite(config.balancePollMs) && config.balancePollMs >= 1_000
    ? config.balancePollMs
    : 30_000;
  ctx.effect(() => {
    if (config.balanceAlert === false) return;
    const account = ctx.get?.("deepseekAccount");
    if (!account || typeof account.getBalance !== "function") {
      board.noteBalanceUnavailable("DeepSeek account service is not available");
      return;
    }
    let stopped = false;
    let inFlight = false;
    const check = async () => {
      if (stopped || inFlight) return;
      inFlight = true;
      try {
        const apiKey = readDeepSeekApiKey(dataDir);
        if (apiKey !== undefined) {
          let response;
          try {
            response = await fetch("https://api.deepseek.com/user/balance", {
              headers: { Authorization: "Bearer " + apiKey, Accept: "application/json" },
              signal: AbortSignal.timeout(15_000),
            });
          } catch {
            if (!stopped) board.noteBalanceUnavailable("DeepSeek API balance request failed");
            return;
          }
          if (stopped) return;
          if (!response.ok) {
            board.noteBalanceUnavailable("DeepSeek API balance HTTP " + String(response.status));
            return;
          }
          let payload;
          try {
            payload = await response.json();
          } catch {
            if (!stopped) board.noteBalanceUnavailable("DeepSeek API balance returned invalid JSON");
            return;
          }
          if (stopped) return;
          const yuan = readApiBalanceYuan(payload);
          if (yuan === null) board.noteBalanceUnavailable("no CNY balance in the DeepSeek API result");
          else board.noteBalance(yuan);
          return;
        }

        const locale = Intl.DateTimeFormat().resolvedOptions().locale || "zh-CN";
        const result = await account.getBalance({
          version: VERSION,
          locale,
          timezoneOffsetSeconds: -new Date().getTimezoneOffset() * 60,
        });
        if (stopped) return;
        if (result === null) {
          board.noteBalanceUnavailable("DeepSeek account is not signed in");
          return;
        }
        if (result?.status === "ready") {
          const yuan = readBalanceYuan(result);
          if (yuan === null) board.noteBalanceUnavailable("no CNY wallet in the balance result");
          else board.noteBalance(yuan);
        } else {
          board.noteBalanceUnavailable("DeepSeek balance request failed");
        }
      } catch (error) {
        if (!stopped) board.noteBalanceUnavailable(String(error?.message ?? error));
      } finally {
        inFlight = false;
      }
    };
    void check();
    const timer = setInterval(() => void check(), balancePollMs);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, "agentbar-touchbar: balance");

  // A heartbeat keeps status.json fresh for the native reader when no model
  // tokens are flowing. It does not bump the state revision.
  const heartbeatMs = Number.isFinite(config.heartbeatMs) && config.heartbeatMs >= 500
    ? config.heartbeatMs
    : 1200;
  ctx.effect(() => {
    const timer = setInterval(writeNow, heartbeatMs);
    return () => clearInterval(timer);
  }, "agentbar-touchbar: heartbeat");

  ctx.effect(() => startNativeCompanion(ctx, config), "agentbar-touchbar: native companion");

  ctx.effect(() => () => {
    try {
      writeStatus(dataDir, { ...board.snapshot(), connected: false, generatedAt: Date.now() });
    } catch {
      /* teardown must not fail because a temporary directory disappeared */
    }
  }, "agentbar-touchbar: disconnected marker");

  console.log("[agentbar-touchbar] active; state " + join(dataDir, "status.json") + " -> " + origin);
}
