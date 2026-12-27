/** Loopback HTTP surface shared by the DSH browser half and the native app. */

export const PREFIX = "/agentbar-touchbar";
const BODY_LIMIT = 64 * 1024;
const CLIENT_HEADER = "x-agentbar-touchbar-client";

function isLoopback(req) {
  const address = req.socket?.remoteAddress ?? "";
  return address === "127.0.0.1" || address === "::1" || address === "::ffff:127.0.0.1";
}

function nativeAuthorized(req, token) {
  return req.headers.authorization === "Bearer " + token;
}

function clientTrusted(req) {
  if (!isLoopback(req)) return false;
  if (req.headers[CLIENT_HEADER] !== "1") return false;
  return String(req.headers["content-type"] ?? "").startsWith("application/json");
}

function send(res, status, body) {
  if (res.headersSent) return;
  res.writeHead(status, {
    "content-type": "application/json; charset=utf-8",
    "cache-control": "no-store",
  });
  res.end(JSON.stringify(body));
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > BODY_LIMIT) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      const raw = Buffer.concat(chunks).toString("utf8");
      if (raw.trim() === "") {
        resolve({});
        return;
      }
      try {
        const value = JSON.parse(raw);
        resolve(value !== null && typeof value === "object" && !Array.isArray(value) ? value : {});
      } catch {
        reject(new Error("invalid JSON"));
      }
    });
    req.on("error", reject);
  });
}

/**
 * Register the whole prefix as anonymous and apply both checks in the handler.
 * A cross-origin page cannot send our custom JSON header without an OPTIONS
 * preflight, and this handler never grants CORS, so the custom header stays a
 * same-origin signal rather than a bearer secret.
 */
export function attachHttp(ctx, board, token, getOrigin) {
  const startedAt = Date.now();

  const handler = async (req, res) => {
    try {
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      const path = url.pathname;
      const method = req.method ?? "GET";

      const isClientRoute = path === PREFIX + "/client-state" || path === PREFIX + "/client-command";
      if (isClientRoute) {
        if (!clientTrusted(req)) {
          send(res, 403, { ok: false, error: "forbidden" });
          return;
        }
        if (method === "POST" && path === PREFIX + "/client-state") {
          const body = await readJson(req);
          const ok = board.reportClient({
            clientId: typeof body.clientId === "string" ? body.clientId : "",
            sessionId: typeof body.sessionId === "string" ? body.sessionId : "",
            draft: typeof body.draft === "string" ? body.draft : "",
            open: body.open !== false,
          });
          send(res, ok ? 200 : 404, { ok });
          return;
        }
        if (method === "GET" && path === PREFIX + "/client-command") {
          const clientId = url.searchParams.get("clientId") ?? "";
          const sessionId = url.searchParams.get("sessionId") ?? "";
          const rawAfter = url.searchParams.get("after");
          const after = rawAfter === null || rawAfter === "" ? null : Number(rawAfter);
          const result = board.clientCommand(
            clientId,
            sessionId,
            Number.isFinite(after) ? after : null,
          );
          send(res, 200, { ok: true, ...result });
          return;
        }
        send(res, method === "OPTIONS" ? 403 : 405, { ok: false, error: "method not allowed" });
        return;
      }

      if (!isLoopback(req) || !nativeAuthorized(req, token)) {
        send(res, 403, { ok: false, error: "forbidden" });
        return;
      }

      if (method === "GET" && path === PREFIX + "/health") {
        send(res, 200, {
          ok: true,
          pid: process.pid,
          uptimeMs: Date.now() - startedAt,
          schemaVersion: 1,
          origin: getOrigin(),
        });
        return;
      }
      if (method === "GET" && path === PREFIX + "/status") {
        send(res, 200, board.snapshot());
        return;
      }
      if (method === "POST" && path === PREFIX + "/stop") {
        const body = await readJson(req);
        const sessionId = typeof body.sessionId === "string" ? body.sessionId : "";
        if (sessionId === "") {
          send(res, 400, { ok: false, error: "sessionId required" });
          return;
        }
        if (!board.stop(sessionId)) {
          send(res, 404, { ok: false, error: "no running agent" });
          return;
        }
        send(res, 200, { ok: true });
        return;
      }
      if (method === "POST" && path === PREFIX + "/send") {
        const body = await readJson(req);
        const sessionId = typeof body.sessionId === "string" ? body.sessionId : "";
        if (sessionId === "") {
          send(res, 400, { ok: false, error: "sessionId required" });
          return;
        }
        const result = board.requestSend(sessionId);
        send(res, result.ok ? 200 : 409, result);
        return;
      }
      if (method === "POST" && path === PREFIX + "/approve") {
        const body = await readJson(req);
        if (typeof body.id !== "string" || !board.decideApproval(body.id, body.outcome)) {
          send(res, 404, { ok: false, error: "approval not pending or invalid outcome" });
          return;
        }
        send(res, 200, { ok: true });
        return;
      }
      if (method === "POST" && path === PREFIX + "/answer") {
        const body = await readJson(req);
        if (typeof body.id !== "string" || !board.answerAsk(body.id, body.answers)) {
          send(res, 400, { ok: false, error: "question not pending or incomplete answers" });
          return;
        }
        send(res, 200, { ok: true });
        return;
      }

      send(res, 404, { ok: false, error: "not found" });
    } catch (error) {
      send(res, 400, { ok: false, error: String(error?.message ?? error) });
    }
  };

  const dispose = ctx.webServer.register({
    kind: "prefix",
    path: PREFIX,
    auth: "anonymous",
    handler,
  });
  return () => dispose();
}
