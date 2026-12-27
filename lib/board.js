/**
 * Incremental DSH session fold, active-conversation observation, pending
 * approval/question ownership, and the small state document the native app
 * renders.  No conversation text leaves this machine.
 */
import { randomUUID } from "node:crypto";
import { basename } from "node:path";
import { balanceAlert, balanceLevel } from "./balance.js";
import {
  CONTENT_LIMIT,
  contentDisplay,
  normalizeText,
  titleDisplay,
  truncate,
  weightedLength,
} from "./display.js";

const CLIENT_ACTIVE_MS = 15_000;
const TRANSCRIPT_MAX_MESSAGES = 12;
const TRANSCRIPT_MAX_CHARS = 1800;
const CONVERSATION_SCROLL_MESSAGES = 4;
const CONVERSATION_SCROLL_CHARS = 700;
const RECHARGE_NOTICE_MS = 5_000;
const DONE_NOTICE_MS = 5_000;

function extractMessageText(message) {
  const content = message?.content;
  if (!Array.isArray(content)) return "";
  return content
    .filter((block) => block?.type === "text" && typeof block.text === "string")
    .map((block) => block.text)
    .join("\n");
}

function extractContentText(content) {
  if (!Array.isArray(content)) return "";
  return content
    .filter((block) => block?.type === "text" && typeof block.text === "string")
    .map((block) => block.text)
    .join("\n");
}

function extractReasoningText(message) {
  const content = message?.content;
  if (!Array.isArray(content)) return "";
  return content
    .filter((block) => block?.type === "reasoning" && typeof block.text === "string")
    .map((block) => block.text)
    .join("\n");
}

function toolSummary(name, rawArguments) {
  let parsed;
  if (typeof rawArguments === "string" && rawArguments.trim() !== "") {
    try {
      parsed = JSON.parse(rawArguments);
    } catch {
      parsed = undefined;
    }
  } else if (rawArguments !== null && typeof rawArguments === "object") {
    parsed = rawArguments;
  }
  let detail = "";
  if (parsed !== null && typeof parsed === "object" && !Array.isArray(parsed)) {
    for (const key of ["description", "title", "command", "file_path", "path", "query", "url", "prompt"]) {
      if (typeof parsed[key] === "string" && parsed[key].trim() !== "") {
        detail = parsed[key];
        break;
      }
    }
    if (detail === "") detail = JSON.stringify(parsed);
  } else if (typeof rawArguments === "string") {
    detail = rawArguments;
  }
  const tool = normalizeText(name);
  const normalized = normalizeText(detail);
  if (normalized === "") return tool || "tool";
  return tool === "" ? normalized : tool + " · " + normalized;
}

function activityDisplay(kind, text) {
  const prefix = kind === "thinking" ? "思考 · " : "操作 · ";
  const room = Math.max(1, CONTENT_LIMIT - weightedLength(prefix));
  return prefix + truncate(text, room, kind === "thinking");
}

function trimTranscript(messages, maxChars = TRANSCRIPT_MAX_CHARS, maxMessages = TRANSCRIPT_MAX_MESSAGES) {
  const out = [];
  let total = 0;
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const text = String(messages[index]?.text ?? "").trim();
    if (text === "") continue;
    const item = { role: String(messages[index].role ?? "assistant"), text };
    if (typeof messages[index]?.label === "string" && messages[index].label !== "") {
      item.label = messages[index].label;
    }
    out.unshift(item);
    total += Array.from(text).length;
    while (out.length > 1 && (out.length > maxMessages || total > maxChars)) {
      const removed = out.shift();
      total -= Array.from(removed.text).length;
    }
    if (out.length === 1 && total > maxChars) {
      out[0].text = Array.from(out[0].text).slice(-maxChars).join("");
      total = maxChars;
    }
  }
  return out;
}

/** Give every text message the (weighted, 10-unit) user question it belongs to. */
function withQuestionLabels(messages) {
  let current = "";
  return messages.map((message) => {
    if (message.role === "user") current = message.text;
    const label = current !== ""
      ? titleDisplay(current)
      : (typeof message.label === "string" && message.label !== "" ? message.label : "未命名");
    return { role: message.role, text: message.text, label };
  });
}

function appendTranscript(row, role, text) {
  if (String(text ?? "").trim() === "") return;
  row.transcript = trimTranscript(withQuestionLabels([...row.transcript, { role, text }]));
}

/** Build the scroll transcript of a historical conversation from raw events. */
export function conversationSnapshotFromEvents(events) {
  let labelText = "";
  const messages = [];
  for (const event of events ?? []) {
    if (event?.type === "user/message" && event.data?.source?.kind === "user") {
      const text = extractContentText(event.data?.content) || extractMessageText(event.data?.message);
      if (text.trim() !== "") {
        labelText = text;
        messages.push({ role: "user", text });
      }
    } else if (event?.type === "assistant/message") {
      const text = extractMessageText(event.data?.message);
      if (text.trim() !== "") messages.push({ role: "assistant", text });
    }
  }
  return { labelText, scroll: trimTranscript(withQuestionLabels(messages)) };
}

function normalizeAnswers(input) {
  if (!Array.isArray(input)) return undefined;
  const answers = [];
  for (const item of input) {
    if (typeof item?.id !== "string") return undefined;
    const selected = Array.isArray(item.selected)
      ? item.selected.filter((value) => typeof value === "string")
      : [];
    const answer = { id: item.id, selected };
    if (typeof item.custom === "string" && item.custom.trim() !== "") answer.custom = item.custom;
    answers.push(answer);
  }
  return answers;
}

export class Board {
  constructor(ctx, options = {}) {
    this.ctx = ctx;
    this.now = options.now ?? Date.now;
    this.rows = new Map();
    this.pending = new Map();
    this.active = undefined;
    this.command = undefined;
    this.commandRevision = 0;
    this.pendingSend = undefined;
    this.alert = undefined;
    this.recharge = undefined;
    this.balance = undefined;
    this.lastBalanceLevel = 0;
    this.lastKnownYuan = undefined;
    this.conversationOrder = [];
    this.conversationCache = new Map();
    this.revision = 0;
    this.listeners = new Set();
    this.startedAt = this.now();
  }

  touch() {
    this.revision += 1;
    for (const listener of this.listeners) {
      try {
        listener();
      } catch {
        /* a broken disk writer must not stop the fold */
      }
    }
  }

  subscribe(listener) {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  row(sessionId) {
    let row = this.rows.get(sessionId);
    if (row === undefined) {
      row = {
        sessionId: String(sessionId),
        lastReplyText: "",
        lastUserText: "",
        liveText: "",
        liveReasoning: "",
        lastReasoning: "",
        transcript: [],
        liveAttemptId: undefined,
        lastTurn: undefined,
        lastError: undefined,
        pendingTools: new Map(),
        lastTool: undefined,
        startedAt: undefined,
        doneUntil: undefined,
        seeded: false,
      };
      this.rows.set(sessionId, row);
    }
    return row;
  }

  forget(sessionId) {
    if (this.rows.has(sessionId)) {
      // Keep the last live view for the conversation carousel after a Session
      // leaves the live registry.
      this.conversationCache.set(sessionId, {
        label: this.conversationLabel(sessionId),
        scroll: trimTranscript(this.scrollFor(sessionId)),
      });
    }
    this.rows.delete(sessionId);
    for (const [id, held] of this.pending) {
      if (held.sessionId === sessionId) this.pending.delete(id);
    }
    if (this.active?.sessionId === sessionId) this.active = undefined;
    this.touch();
  }

  /** Seed the last committed assistant text when this plugin attaches mid-session. */
  seed(sessionId) {
    const row = this.row(sessionId);
    if (row.seeded) return row;
    row.seeded = true;
    try {
      const session = this.ctx.sessions?.get?.(sessionId);
      const events = typeof session?.ownEvents === "function" ? session.ownEvents() : [];

      // Latest real user prompt, plus the latest committed reply text across
      // all turns (a reply from the previous turn is still the latest reply
      // while a new turn is only doing tool work).
      let lastUserIndex = -1;
      for (let index = events.length - 1; index >= 0; index -= 1) {
        const event = events[index];
        if (event?.type === "user/message" && event.data?.source?.kind === "user") {
          const text = extractContentText(event.data?.content) || extractMessageText(event.data?.message);
          if (text.trim() !== "") {
            row.lastUserText = text;
            lastUserIndex = index;
            break;
          }
        }
      }
      if (row.lastReplyText.trim() === "") {
        for (let index = events.length - 1; index >= 0; index -= 1) {
          const event = events[index];
          if (event?.type !== "assistant/message") continue;
          const text = extractMessageText(event.data?.message);
          if (text.trim() !== "") {
            row.lastReplyText = text;
            break;
          }
        }
      }

      // Conversation text for horizontal Touch Bar scrolling. Only real user
      // prompts and assistant text blocks; reasoning and tool rows are omitted.
      const recent = [];
      for (let index = events.length - 1; index >= 0; index -= 1) {
        const event = events[index];
        if (event?.type === "user/message" && event.data?.source?.kind === "user") {
          const text = extractContentText(event.data?.content) || extractMessageText(event.data?.message);
          if (text.trim() !== "") recent.unshift({ role: "user", text });
        } else if (event?.type === "assistant/message") {
          const text = extractMessageText(event.data?.message);
          if (text.trim() !== "") recent.unshift({ role: "assistant", text });
        }
        if (recent.length >= TRANSCRIPT_MAX_MESSAGES) break;
      }
      row.transcript = trimTranscript(withQuestionLabels(recent));

      // Reconstruct open tools and the newest reasoning only from the current
      // (last) user-prompt interval so an old turn's reasoning is not shown.
      if (lastUserIndex >= 0) {
        const openTools = new Map();
        let reasoning = "";
        for (let index = lastUserIndex + 1; index < events.length; index += 1) {
          const event = events[index];
          const data = event?.data ?? {};
          if (event?.type === "assistant/message") {
            reasoning = extractReasoningText(data.message);
            const text = extractMessageText(data.message);
            if (text.trim() !== "") row.lastReplyText = text;
          } else if (event?.type === "tool/call") {
            const callId = String(data.callId ?? "tool-" + index);
            openTools.set(callId, {
              name: String(data.name ?? "tool"),
              arguments: data.arguments ?? "",
              at: typeof event.time === "number" ? event.time : 0,
            });
          } else if (event?.type === "tool/result") {
            if (data.callId) openTools.delete(String(data.callId));
            else openTools.clear();
          } else if (event?.type === "turn/end") {
            openTools.clear();
            reasoning = "";
          }
        }
        row.pendingTools = openTools;
        row.lastReasoning = reasoning;
      }
    } catch {
      /* seeding is best effort; live events still fill the row */
    }
    return row;
  }

  isChild(sessionId) {
    try {
      return this.ctx.sessions?.get?.(sessionId)?.header?.origin === "subagent";
    } catch {
      return false;
    }
  }

  isBusy(sessionId) {
    try {
      return this.ctx.agents?.get?.(sessionId)?.status === "running";
    } catch {
      return false;
    }
  }

  onSessionEvent(session, event) {
    const sessionId = String(session?.id ?? "");
    if (sessionId === "") return;
    const row = this.seed(sessionId);
    const data = event?.data ?? {};
    const at = typeof event?.time === "number" ? event.time : this.now();
    switch (event?.type) {
      case "turn/start":
        row.startedAt = at;
        row.doneUntil = undefined;
        row.pendingTools.clear();
        row.lastError = undefined;
        row.liveText = "";
        row.liveReasoning = "";
        row.lastReasoning = "";
        row.liveAttemptId = undefined;
        this.pendingSend = undefined;
        break;
      case "assistant/message": {
        const text = extractMessageText(data.message);
        if (text.trim() !== "") {
          row.lastReplyText = text;
          appendTranscript(row, "assistant", text);
        }
        row.lastReasoning = extractReasoningText(data.message);
        row.liveText = "";
        row.liveReasoning = "";
        row.liveAttemptId = undefined;
        break;
      }
      case "tool/call": {
        if (row.liveReasoning.trim() !== "") row.lastReasoning = row.liveReasoning;
        row.liveReasoning = "";
        const callId = String(data.callId ?? "tool-" + at);
        row.pendingTools.set(callId, {
          name: String(data.name ?? "tool"),
          arguments: data.arguments ?? "",
          at,
        });
        row.lastTool = { name: String(data.name ?? "tool"), callId: data.callId, at };
        break;
      }
      case "tool/result":
        if (data.callId) row.pendingTools.delete(String(data.callId));
        else row.pendingTools.clear();
        break;
      case "turn/end":
        row.startedAt = undefined;
        row.pendingTools.clear();
        row.liveText = "";
        row.liveReasoning = "";
        row.lastReasoning = "";
        row.liveAttemptId = undefined;
        row.lastTurn = {
          at,
          reason: String(data.reason?.kind ?? "completed"),
        };
        row.doneUntil = row.lastTurn.reason === "completed"
          ? this.now() + DONE_NOTICE_MS
          : undefined;
        break;
      case "user/message":
        row.lastError = undefined;
        if (data.source?.kind === "user") {
          const text = extractContentText(data.content) || extractMessageText(data.message);
          if (text.trim() !== "") {
            row.lastUserText = text;
            appendTranscript(row, "user", text);
          }
          row.lastReasoning = "";
          row.doneUntil = undefined;
        }
        break;
      default:
        break;
    }
    this.touch();
  }

  onAssistantStream(payload) {
    const sessionId = String(payload?.agent?.id ?? payload?.agent?.session?.id ?? "");
    if (sessionId === "") return;
    const frame = payload?.frame;
    if (frame === undefined) return;
    const row = this.seed(sessionId);
    switch (frame.type) {
      case "start":
        row.liveAttemptId = frame.attemptId;
        row.liveText = "";
        row.liveReasoning = "";
        row.lastReasoning = "";
        break;
      case "chunk":
        if (row.liveAttemptId !== undefined && row.liveAttemptId !== frame.attemptId) {
          row.liveAttemptId = frame.attemptId;
          row.liveText = "";
          row.liveReasoning = "";
          row.lastReasoning = "";
        }
        if (frame.chunk?.type === "text-delta" && typeof frame.chunk.text === "string") {
          row.liveText += frame.chunk.text;
        } else if (frame.chunk?.type === "reasoning-delta" && typeof frame.chunk.text === "string") {
          row.liveReasoning += frame.chunk.text;
        }
        break;
      case "end":
        if (frame.outcome?.kind === "abandoned" || frame.outcome?.eventType === "assistant/attempt") {
          row.liveText = "";
          row.liveReasoning = "";
        }
        row.liveAttemptId = undefined;
        break;
      default:
        break;
    }
    this.touch();
  }

  onAgentError(sessionId, error) {
    if (!sessionId) return;
    this.seed(sessionId).lastError = String(error?.message ?? error ?? "agent error").slice(0, 200);
    this.touch();
  }

  titleFor(sessionId) {
    try {
      const session = this.ctx.sessions?.get?.(sessionId);
      if (!session) return "未命名";
      const title = this.ctx.get?.("sessionTitle")?.get?.(session)?.title;
      if (typeof title === "string" && title.trim() !== "") return title.trim();
    } catch {
      /* optional title fold */
    }
    return "未命名";
  }

  latestReply(sessionId) {
    const row = this.seed(sessionId);
    // While an agent is doing tool work before it has emitted any assistant
    // text, the latest user message is the only current conversation text.
    // Using it as a fallback keeps the busy bar informative; the moment any
    // streamed or committed assistant text exists, that reply wins.
    return row.liveText.trim() !== "" ? row.liveText
      : row.lastReplyText.trim() !== "" ? row.lastReplyText
      : row.lastUserText;
  }

  /** The live activity shown above the latest reply on a busy Touch Bar. */
  busyActivity(sessionId) {
    const row = this.seed(sessionId);
    if (row.pendingTools.size > 0) {
      const active = Array.from(row.pendingTools.values())
        .sort((a, b) => (b.at ?? 0) - (a.at ?? 0))[0];
      return {
        kind: "tool",
        display: activityDisplay("tool", toolSummary(active.name, active.arguments)),
      };
    }
    const reasoning = row.liveReasoning.trim() !== "" ? row.liveReasoning : row.lastReasoning;
    if (reasoning.trim() !== "") {
      return { kind: "thinking", display: activityDisplay("thinking", reasoning) };
    }
    return null;
  }

  scrollFor(sessionId) {
    const row = this.seed(sessionId);
    const messages = [...row.transcript];
    if (row.liveText.trim() !== "") {
      const lastUser = [...messages].reverse().find((message) => message.role === "user");
      messages.push({
        role: "assistant",
        text: row.liveText,
        label: lastUser?.label ?? titleDisplay(row.lastUserText),
      });
    }
    return trimTranscript(withQuestionLabels(messages));
  }

  /** The left chip follows the newest human prompt instead of a fixed title. */
  conversationLabel(sessionId) {
    const row = this.seed(sessionId);
    const latest = row.lastUserText.trim();
    return titleDisplay(latest !== "" ? latest : this.titleFor(sessionId));
  }

  /** The default left-chip text when the card is not showing history. */
  projectName(sessionId) {
    try {
      const cwd = this.ctx.sessions?.get?.(sessionId)?.header?.cwd;
      if (typeof cwd === "string" && cwd.trim() !== "") {
        const name = basename(cwd);
        if (name !== "") return titleDisplay(name);
      }
    } catch {
      /* fall back to the Session title */
    }
    return titleDisplay(this.titleFor(sessionId));
  }

  setConversationOrder(ids) {
    const next = Array.from(new Set(
      (Array.isArray(ids) ? ids : []).filter((id) => typeof id === "string" && id !== ""),
    ));
    if (next.length === this.conversationOrder.length
        && next.every((id, index) => id === this.conversationOrder[index])) return false;
    this.conversationOrder = next;
    this.touch();
    return true;
  }

  setConversationHistory(sessionId, value) {
    if (typeof sessionId !== "string" || sessionId === "") return false;
    const scroll = trimTranscript(withQuestionLabels(Array.isArray(value?.scroll) ? value.scroll : []));
    const label = titleDisplay(typeof value?.labelText === "string" ? value.labelText : "");
    const old = this.conversationCache.get(sessionId);
    if (old !== undefined && old.label === label && old.scroll.length === scroll.length
        && old.scroll.every((message, index) => message.role === scroll[index].role
          && message.text === scroll[index].text)) return false;
    this.conversationCache.set(sessionId, { label, scroll });
    this.touch();
    return true;
  }

  conversationList(activeId) {
    const ids = [...this.conversationOrder];
    if (typeof activeId === "string" && !ids.includes(activeId)) ids.push(activeId);
    const out = [];
    for (const id of ids) {
      if (id === activeId) {
        out.push({ id, label: this.conversationLabel(id), scroll: this.scrollFor(id) });
      } else if (this.ctx.sessions?.get?.(id)) {
        this.seed(id);
        const scroll = trimTranscript(this.scrollFor(id), CONVERSATION_SCROLL_CHARS, CONVERSATION_SCROLL_MESSAGES);
        if (scroll.length === 0) continue;
        out.push({
          id,
          label: this.conversationLabel(id),
          scroll,
        });
      } else {
        const cached = this.conversationCache.get(id);
        if (cached !== undefined) {
          const scroll = trimTranscript(cached.scroll, CONVERSATION_SCROLL_CHARS, CONVERSATION_SCROLL_MESSAGES);
          if (scroll.length === 0) continue;
          out.push({
            id,
            label: cached.label,
            scroll,
          });
        }
      }
    }
    return out;
  }

  /** Apply one DeepSeek account balance reading. Only a worsening level triggers
   *  the timed full-bar alert; staying below the same threshold does not spam. */
  seedBalance(balance) {
    if (balance?.available !== true || typeof balance.yuan !== "number"
        || !Number.isFinite(balance.yuan)) return;
    this.lastKnownYuan = Math.round(balance.yuan * 100) / 100;
    this.lastBalanceLevel = Number.isFinite(balance.level)
      ? balance.level
      : balanceLevel(this.lastKnownYuan);
  }

  noteBalance(yuan) {
    if (typeof yuan !== "number" || !Number.isFinite(yuan)) return false;
    const level = balanceLevel(yuan);
    const now = this.now();
    const rounded = Math.round(yuan * 100) / 100;
    const previousYuan = this.lastKnownYuan;
    const increased = previousYuan !== undefined && rounded > previousYuan + 1e-9;
    this.lastKnownYuan = rounded;
    const changed = this.balance?.available !== true
      || this.balance.yuan !== rounded
      || this.balance.level !== level;
    const previous = this.lastBalanceLevel;
    this.lastBalanceLevel = level;
    this.balance = { available: true, yuan: rounded, level, checkedAt: now };
    const triggered = level > previous;
    if (increased) {
      // A top-up is good news: clear any still-running low-balance warning
      // and show the green confirmation instead.
      this.alert = undefined;
      this.recharge = {
        id: randomUUID(),
        message: "收到你的充值啦！",
        startedAt: now,
        endsAt: now + RECHARGE_NOTICE_MS,
        durationMs: RECHARGE_NOTICE_MS,
      };
    } else if (triggered) {
      this.alert = balanceAlert(level, now);
      this.recharge = undefined;
    }
    if (changed || triggered || increased) this.touch();
    return triggered;
  }

  noteBalanceUnavailable(message) {
    const now = this.now();
    const error = typeof message === "string" && message !== "" ? message.slice(0, 120) : undefined;
    const changed = this.balance?.available !== false || this.balance?.error !== error;
    this.balance = {
      available: false,
      checkedAt: now,
      ...(error === undefined ? {} : { error }),
    };
    if (changed) this.touch();
  }

  /** The browser half reports the visible session and its current composer text. */
  reportClient(input) {
    const clientId = typeof input?.clientId === "string" ? input.clientId : "";
    const sessionId = typeof input?.sessionId === "string" ? input.sessionId : "";
    if (clientId === "" || sessionId === "") return false;

    if (input.open === false) {
      if (this.active?.clientId === clientId && this.active?.sessionId === sessionId) {
        this.active = undefined;
        this.pendingSend = undefined;
        this.touch();
      }
      return true;
    }

    if (!this.ctx.sessions?.get?.(sessionId)) return false;
    this.seed(sessionId);
    const draft = typeof input.draft === "string" ? input.draft : "";
    const old = this.active;
    const same = old !== undefined
      && old.clientId === clientId
      && old.sessionId === sessionId
      && old.draft === draft;
    if (!same && this.pendingSend?.clientId === clientId
        && (this.pendingSend.draft !== draft || this.pendingSend.sessionId !== sessionId)) {
      this.pendingSend = undefined;
    }
    this.active = { clientId, sessionId, draft, observedAt: this.now() };
    if (!same) this.touch();
    return true;
  }

  activeClient() {
    const active = this.active;
    if (active === undefined) return undefined;
    if (this.now() - active.observedAt > CLIENT_ACTIVE_MS) return undefined;
    if (!this.ctx.sessions?.get?.(active.sessionId)) return undefined;
    return active;
  }

  holdApproval(request, next) {
    const sessionId = String(request?.agent?.id ?? "");
    if (sessionId === "" || this.isChild(sessionId)) return next();
    const id = randomUUID();
    const held = new Promise((resolve) => {
      this.pending.set(id, {
        kind: "approval",
        id,
        sessionId,
        title: this.titleFor(sessionId),
        toolName: String(request.toolName ?? "tool"),
        reason: typeof request.reason === "string" && request.reason.trim() !== ""
          ? request.reason
          : request.displayReason?.en,
        resolve,
        at: this.now(),
      });
      this.touch();
      request.signal?.addEventListener("abort", () => {
        if (this.pending.delete(id)) this.touch();
      }, { once: true });
    });
    return Promise.race([held, next()]).finally(() => {
      if (this.pending.delete(id)) this.touch();
    });
  }

  holdAsk(request, next) {
    const sessionId = String(request?.agent?.id ?? "");
    if (sessionId === "") return next();
    const originalSignal = request.signal;
    const downstream = new AbortController();
    request.signal = originalSignal
      ? AbortSignal.any([originalSignal, downstream.signal])
      : downstream.signal;
    const id = randomUUID();
    const questions = (request.questions ?? []).map((item) => ({
      id: String(item.id),
      question: String(item.question ?? ""),
      ...(item.header === undefined ? {} : { header: String(item.header) }),
      ...(item.detail === undefined ? {} : { detail: String(item.detail) }),
      ...(item.multiSelect === true ? { multiSelect: true } : {}),
      ...(Array.isArray(item.options)
        ? {
            options: item.options.map((option) => ({
              label: String(option.label ?? ""),
              ...(option.description === undefined ? {} : { description: String(option.description) }),
            })),
          }
        : {}),
    }));
    const held = new Promise((resolve) => {
      this.pending.set(id, {
        kind: "ask",
        id,
        sessionId,
        title: this.titleFor(sessionId),
        questions,
        resolve,
        at: this.now(),
      });
      this.touch();
      request.signal?.addEventListener("abort", () => {
        if (this.pending.delete(id)) this.touch();
      }, { once: true });
    });
    return Promise.race([held, Promise.resolve().then(next)]).finally(() => {
      downstream.abort(new Error("Question settled through another answerer"));
      if (originalSignal === undefined) delete request.signal;
      else request.signal = originalSignal;
      if (this.pending.delete(id)) this.touch();
    });
  }

  decideApproval(id, outcome) {
    const held = this.pending.get(id);
    if (held?.kind !== "approval") return false;
    if (outcome !== "allowed-once" && outcome !== "rejected") return false;
    this.pending.delete(id);
    this.touch();
    held.resolve(outcome);
    return true;
  }

  answerAsk(id, rawAnswers) {
    const held = this.pending.get(id);
    if (held?.kind !== "ask") return false;
    const answers = normalizeAnswers(rawAnswers);
    if (answers === undefined) return false;
    const byId = new Map(answers.map((answer) => [answer.id, answer]));
    if (byId.size !== held.questions.length) return false;
    for (const question of held.questions) {
      if (!byId.has(question.id)) return false;
    }
    this.pending.delete(id);
    this.touch();
    held.resolve({ answers });
    return true;
  }

  stop(sessionId) {
    try {
      const agent = this.ctx.agents?.get?.(sessionId);
      if (!agent || typeof agent.cancel !== "function" || agent.status !== "running") return false;
      agent.cancel({ kind: "user" }, { keepInbox: true });
      return true;
    } catch {
      return false;
    }
  }

  requestSend(sessionId) {
    const active = this.activeClient();
    if (active === undefined || active.sessionId !== sessionId) {
      return { ok: false, error: "session is not the open conversation" };
    }
    if (this.isBusy(sessionId)) return { ok: false, error: "agent is running" };
    if (active.draft.trim() === "") return { ok: false, error: "composer is empty" };
    if (this.pendingSend !== undefined
        && this.pendingSend.clientId === active.clientId
        && this.pendingSend.sessionId === sessionId
        && this.pendingSend.draft === active.draft
        && this.now() - this.pendingSend.at < 3_000) {
      return { ok: false, error: "send already queued" };
    }
    this.commandRevision += 1;
    this.command = {
      revision: this.commandRevision,
      kind: "send",
      sessionId,
      clientId: active.clientId,
    };
    this.pendingSend = {
      clientId: active.clientId,
      sessionId,
      draft: active.draft,
      at: this.now(),
    };
    this.touch();
    return { ok: true, revision: this.commandRevision };
  }

  clientCommand(clientId, sessionId, after) {
    const current = this.command;
    const eligible = current !== undefined
      && current.clientId === clientId
      && current.sessionId === sessionId;
    if (after === undefined || after === null) {
      return { revision: this.commandRevision, command: null };
    }
    if (!eligible || current.revision <= after) {
      return { revision: this.commandRevision, command: null };
    }
    return { revision: this.commandRevision, command: current };
  }

  interactionFor(activeSessionId) {
    const all = Array.from(this.pending.values());
    if (all.length === 0) return undefined;
    const preferred = all.find((item) => item.sessionId === activeSessionId) ?? all[0];
    if (preferred.kind === "approval") {
      return {
        kind: "approval",
        id: preferred.id,
        sessionId: preferred.sessionId,
        toolName: preferred.toolName,
        prompt: preferred.reason || `${preferred.toolName} 请求执行`,
        approveLabel: "允许",
        rejectLabel: "拒绝",
      };
    }
    return {
      kind: "ask",
      id: preferred.id,
      sessionId: preferred.sessionId,
      title: "DSH 提问",
      questions: preferred.questions,
    };
  }

  isDone(sessionId) {
    const row = this.seed(sessionId);
    return row.doneUntil !== undefined && this.now() < row.doneUntil;
  }

  isDaze(sessionId) {
    const row = this.seed(sessionId);
    return row.liveText.trim() === "" && row.liveReasoning.trim() === "" && row.pendingTools.size === 0;
  }

  sessionState(active) {
    if (active === undefined) return null;
    const sessionId = active.sessionId;
    const done = this.isDone(sessionId);
    const busy = !done && this.isBusy(sessionId);
    const daze = busy && this.isDaze(sessionId);
    const title = this.titleFor(sessionId);
    const draft = active.draft;
    const content = done ? "工作完成！" : busy ? this.latestReply(sessionId) : draft;
    const activity = busy && !daze ? this.busyActivity(sessionId) : null;
    return {
      id: sessionId,
      title,
      titleShort: titleDisplay(title),
      label: this.conversationLabel(sessionId),
      project: this.projectName(sessionId),
      state: busy ? "busy" : "idle",
      busy,
      display: done ? "工作完成！" : contentDisplay(content, busy ? "busy" : "idle"),
      ...(done ? { done: true } : {}),
      ...(daze ? { daze: true } : {}),
      ...(activity === null ? {} : { activity }),
      scroll: this.scrollFor(sessionId),
      action: busy ? "stop" : "send",
      canStop: busy,
      canSend: !busy && draft.trim() !== "",
      updatedAt: this.now(),
    };
  }

  snapshot() {
    const active = this.activeClient();
    const session = this.sessionState(active);
    const now = this.now();
    const alert = this.alert !== undefined && this.alert.endsAt > now ? this.alert : null;
    const recharge = this.recharge !== undefined && this.recharge.endsAt > now ? this.recharge : null;
    return {
      schemaVersion: 1,
      connected: true,
      revision: this.revision,
      generatedAt: this.now(),
      session,
      conversations: this.conversationList(active?.sessionId),
      interaction: this.interactionFor(active?.sessionId),
      waitingCount: this.pending.size,
      ...(this.balance === undefined ? {} : { balance: this.balance }),
      ...(alert === null ? {} : { alert }),
      ...(recharge === null ? {} : { recharge }),
      app: {
        bundleId: "com.deepseek.dsh",
        profile: process.env.DSH_PROFILE ?? "",
      },
    };
  }
}
