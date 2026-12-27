import test from "node:test";
import assert from "node:assert/strict";
import { Board } from "../lib/board.js";
import { contentDisplay, titleDisplay, truncate, weightedLength } from "../lib/display.js";

function fixture() {
  const session = { id: "s1", header: { origin: "main" }, ownEvents: () => [] };
  const agent = {
    id: "s1",
    status: "idle",
    cancelCalls: [],
    cancel(cause, options) {
      this.cancelCalls.push({ cause, options });
      this.status = "idle";
    },
  };
  const title = { value: "今天的会话" };
  const ctx = {
    sessions: { get: (id) => (id === "s1" ? session : undefined), list: () => [session] },
    agents: { get: (id) => (id === "s1" ? agent : undefined) },
    get(name) {
      return name === "sessionTitle" ? { get: () => ({ title: title.value }) } : undefined;
    },
  };
  let now = 1_000_000;
  const board = new Board(ctx, { now: () => now });
  return {
    ctx,
    board,
    session,
    agent,
    title,
    advance(ms) { now += ms; },
    active(draft = "你好，DSH") {
      return board.reportClient({ clientId: "c1", sessionId: "s1", draft, open: true });
    },
  };
}

function assistantEvent(text) {
  return {
    type: "assistant/message",
    time: 10,
    data: {
      message: { role: "assistant", content: [{ type: "reasoning", text: "内部思考" }, { type: "text", text }] },
    },
  };
}

test("idle shows the composer text truncated to ten/ thirty characters", () => {
  const f = fixture();
  f.title.value = "a".repeat(21);
  assert.equal(f.active("一".repeat(31)), true);
  const snapshot = f.board.snapshot();
  assert.equal(snapshot.session.titleShort, "a".repeat(20) + "...");
  assert.equal(snapshot.session.display, "一".repeat(30) + "...");
  assert.equal(snapshot.session.busy, false);
  assert.equal(snapshot.session.action, "send");
  assert.equal(snapshot.session.canSend, true);
});

test("empty composer keeps the Send button but disables it", () => {
  const f = fixture();
  f.active("");
  const snapshot = f.board.snapshot();
  assert.equal(snapshot.session.display, "输入框为空");
  assert.equal(snapshot.session.action, "send");
  assert.equal(snapshot.session.canSend, false);
});

test("busy follows live text and committed assistant text, then returns to the draft on idle", () => {
  const f = fixture();
  f.active("草稿");
  f.agent.status = "running";
  f.board.onSessionEvent(f.session, { type: "turn/start", time: 10, data: { turn: 1 } });
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "start", attemptId: "a1", turn: 1, step: 1, revision: 1 } });
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "chunk", attemptId: "a1", index: 0, time: 11, revision: 1, chunk: { type: "text-delta", index: 0, text: "a".repeat(61) } } });

  let snapshot = f.board.snapshot();
  assert.equal(snapshot.session.busy, true);
  assert.equal(snapshot.session.action, "stop");
  assert.equal(snapshot.session.display, "a".repeat(60) + "...");
  assert.equal(snapshot.session.canStop, true);

  f.board.onSessionEvent(f.session, assistantEvent("这就是最新回复"));
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.display, "这就是最新回复");

  f.agent.status = "idle";
  f.board.onSessionEvent(f.session, { type: "turn/end", time: 12, data: { turn: 1, reason: { kind: "completed" } } });
  f.board.touch();
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.busy, false);
  assert.equal(snapshot.session.done, true);
  assert.equal(snapshot.session.display, "工作完成！");
  f.advance(5_001);
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.done, undefined);
  assert.equal(snapshot.session.display, "草稿");
  assert.equal(snapshot.session.action, "send");
});

test("an idle empty composer shows the clock only after ten quiet seconds since work completed", () => {
  const f = fixture();
  f.active("");
  f.agent.status = "running";
  f.board.onSessionEvent(f.session, { type: "turn/start", time: 20, data: { turn: 1 } });
  f.agent.status = "idle";
  f.board.onSessionEvent(f.session,
    { type: "turn/end", time: 21, data: { turn: 1, reason: { kind: "completed" } } });

  let snapshot = f.board.snapshot();
  assert.equal(snapshot.session.done, true);
  assert.equal(snapshot.session.clock, undefined);
  f.advance(5_001);
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.done, undefined);
  assert.equal(snapshot.session.clock, undefined);
  f.advance(4_999);
  assert.equal(f.board.snapshot().session.clock, true);

  f.active("要写点什么");
  assert.equal(f.board.snapshot().session.clock, undefined);
  f.active("");
  assert.equal(f.board.snapshot().session.clock, undefined);
  f.advance(9_999);
  assert.equal(f.board.snapshot().session.clock, undefined);
  f.advance(1);
  assert.equal(f.board.snapshot().session.clock, true);

  f.agent.status = "running";
  f.board.onSessionEvent(f.session, { type: "turn/start", time: 22, data: { turn: 2 } });
  assert.equal(f.board.snapshot().session.clock, undefined);
});

test("last committed assistant text is seeded from session history", () => {
  const f = fixture();
  f.session.ownEvents = () => [
    assistantEvent("早一点"),
    { type: "tool/call", time: 2, data: { callId: "x", name: "Bash" } },
    assistantEvent("最近的一条回复"),
  ];
  f.agent.status = "running";
  f.active("草稿");
  assert.equal(f.board.snapshot().session.display, "最近的一条回复");
});

test("busy without reply text falls back to the latest user prompt, then switches to assistant text", () => {
  const f = fixture();
  const prompt = "这是一个很长很长的用户问题用来验证忙碌时回退到最后一句";
  f.active("草稿");
  f.agent.status = "running";
  f.board.onSessionEvent(f.session, {
    type: "user/message",
    time: 20,
    data: { source: { kind: "user" }, content: [{ type: "text", text: prompt }] },
  });
  assert.equal(f.board.snapshot().session.display, contentDisplay(prompt, "busy"));

  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "start", attemptId: "a1", turn: 1, step: 1, revision: 1 } });
  const reply = "这是正在流式生成的助手回复，最后的文字应该出现";
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "chunk", attemptId: "a1", index: 0, time: 21, revision: 1, chunk: { type: "text-delta", index: 0, text: reply } } });
  assert.equal(f.board.snapshot().session.display, contentDisplay(reply, "busy"));
});

test("busy activity exposes streaming reasoning and the running tool beside the latest reply", () => {
  const f = fixture();
  f.active("草稿");
  f.agent.status = "running";
  f.board.onSessionEvent(f.session, { type: "turn/start", time: 30, data: { turn: 2 } });
  assert.equal(f.board.snapshot().session.daze, true, "busy with no model output is the whale state");
  assert.equal(f.board.snapshot().session.activity, undefined);
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "start", attemptId: "r1", turn: 2, step: 1, revision: 1 } });
  const reasoning = "我先读一遍现有实现，再修改触控栏的布局并验证所有按钮。";
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "chunk", attemptId: "r1", index: 0, time: 31, revision: 1, chunk: { type: "reasoning-delta", index: 0, text: reasoning } } });

  let snapshot = f.board.snapshot();
  const thinkingPrefix = "思考 · ";
  assert.equal(snapshot.session.activity.kind, "thinking");
  assert.equal(
    snapshot.session.activity.display,
    thinkingPrefix + truncate(reasoning, 30 - weightedLength(thinkingPrefix), true),
  );
  assert.equal(snapshot.session.display, "正在处理", "the reply line keeps its existing fallback until reply text exists");

  f.board.onSessionEvent(f.session, {
    type: "tool/call",
    time: 32,
    data: {
      callId: "call-1",
      name: "Bash",
      arguments: JSON.stringify({ description: "检查 Touch Bar 附加状态", command: "cat status.json" }),
    },
  });
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.activity.kind, "tool");
  assert.match(snapshot.session.activity.display, /^操作 · Bash · 检查 Touch Bar/);

  f.board.onSessionEvent(f.session, { type: "tool/result", time: 33, data: { callId: "call-1" } });
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.daze, true, "after a tool, before new model output, show the whale again");
  assert.equal(snapshot.session.activity, undefined);
});

test("scroll transcript keeps user and assistant text but never reasoning or tool rows", () => {
  const f = fixture();
  f.active("草稿");
  f.board.onSessionEvent(f.session, {
    type: "user/message",
    time: 40,
    data: { source: { kind: "user" }, content: [{ type: "text", text: "请帮我检查这个实现" }] },
  });
  f.board.onSessionEvent(f.session, {
    type: "assistant/message",
    time: 41,
    data: { message: { role: "assistant", content: [
      { type: "reasoning", text: "这是不该出现在滚动内容里的思考" },
      { type: "text", text: "这是回复正文。" },
    ] } },
  });
  f.board.onSessionEvent(f.session, {
    type: "assistant/message",
    time: 42,
    data: { message: { role: "assistant", content: [{ type: "tool-call", name: "Bash", id: "c", arguments: "{}" }] } },
  });
  f.agent.status = "running";
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "start", attemptId: "s", turn: 2, step: 1, revision: 1 } });
  f.board.onAssistantStream({ agent: { id: "s1" }, frame: { type: "chunk", attemptId: "s", index: 0, time: 43, revision: 1, chunk: { type: "text-delta", index: 0, text: "正在流式生成的正文" } } });

  const scroll = f.board.snapshot().session.scroll;
  assert.deepEqual(scroll, [
    { role: "user", text: "请帮我检查这个实现", label: "请帮我检查这个实现" },
    { role: "assistant", text: "这是回复正文。", label: "请帮我检查这个实现" },
    { role: "assistant", text: "正在流式生成的正文", label: "请帮我检查这个实现" },
  ]);
});

test("balance alerts trigger only on a worsening level and expire by duration", () => {
  const f = fixture();
  assert.equal(f.board.noteBalance(0.6), false);
  assert.equal(f.board.snapshot().alert, undefined);
  assert.equal(f.board.snapshot().balance.yuan, 0.6);

  assert.equal(f.board.noteBalance(0.4), true);
  let alert = f.board.snapshot().alert;
  assert.equal(alert.message, "余额低于0.5元，去");
  assert.equal(alert.endsAt - alert.startedAt, 5_000);
  assert.equal(alert.flash, false);
  assert.equal(f.board.noteBalance(0.45), false, "staying in the same level does not re-trigger");

  assert.equal(f.board.noteBalance(0.15), true);
  alert = f.board.snapshot().alert;
  assert.equal(alert.message, "余额低于0.2元，去");
  assert.equal(alert.durationMs, 10_000);
  assert.equal(f.board.noteBalance(0.05), true);
  alert = f.board.snapshot().alert;
  assert.equal(alert.message, "余额低于0.1元，去");
  assert.equal(alert.durationMs, 15_000);
  assert.equal(alert.flash, true);

  f.advance(15_001);
  assert.equal(f.board.snapshot().alert, undefined, "the alert disappears after its duration");
  assert.equal(f.board.noteBalance(0.08), false, "the same level does not spam another alert after expiry");

  assert.equal(f.board.noteBalance(0.8), false);
  assert.equal(f.board.noteBalance(0.3), true, "a new dip after recovery triggers again");
});

test("balance check failures never create an alert", () => {
  const f = fixture();
  f.board.noteBalanceUnavailable("not signed in");
  assert.equal(f.board.snapshot().balance.available, false);
  assert.equal(f.board.snapshot().balance.error, "not signed in");
  assert.equal(f.board.snapshot().alert, undefined);
});

test("a balance increase shows the green recharge notice for five seconds", () => {
  const f = fixture();
  f.board.noteBalance(0.4);
  assert.equal(f.board.snapshot().alert.message, "余额低于0.5元，去");
  f.board.noteBalanceUnavailable("network");

  f.board.noteBalance(0.6);
  let snapshot = f.board.snapshot();
  assert.equal(snapshot.alert, undefined, "a top-up clears the old low-balance warning");
  assert.equal(snapshot.recharge.message, "收到你的充值啦！");
  assert.equal(snapshot.recharge.durationMs, 5_000);
  assert.equal(snapshot.recharge.endsAt - snapshot.recharge.startedAt, 5_000);

  f.advance(5_001);
  assert.equal(f.board.snapshot().recharge, undefined);
  f.board.noteBalance(0.6);
  assert.equal(f.board.snapshot().recharge, undefined, "same balance does not repeat");
  f.board.noteBalance(0.55);
  assert.equal(f.board.snapshot().recharge, undefined, "a decrease is not a recharge");
  f.board.noteBalance(0.56);
  assert.equal(f.board.snapshot().recharge?.message, "收到你的充值啦！",
    "any increase over the last successful reading counts, even while still below 0.5");
});

test("the last successful balance survives a plugin reload", () => {
  const f = fixture();
  f.board.seedBalance({ available: true, yuan: 0.4, level: 1 });
  f.board.noteBalance(0.6);
  assert.equal(f.board.snapshot().alert, undefined);
  assert.equal(f.board.snapshot().recharge?.message, "收到你的充值啦！");
});

test("the round label follows the latest user prompt while the conversation title stays stable", () => {
  const f = fixture();
  f.title.value = "原始会话标题";
  f.active("草稿");
  let snapshot = f.board.snapshot();
  assert.equal(snapshot.session.label, titleDisplay("原始会话标题"));
  assert.equal(snapshot.session.titleShort, titleDisplay("原始会话标题"));

  const firstPrompt = "帮我做一个能连续滑动的触控栏插件";
  f.board.onSessionEvent(f.session, {
    type: "user/message", time: 50,
    data: { source: { kind: "user" }, content: [{ type: "text", text: firstPrompt }] },
  });
  snapshot = f.board.snapshot();
  assert.equal(snapshot.session.label, titleDisplay(firstPrompt));
  assert.equal(snapshot.session.titleShort, titleDisplay("原始会话标题"));
  f.board.onSessionEvent(f.session, {
    type: "user/message", time: 51,
    data: { source: { kind: "user" }, content: [{ type: "text", text: "继续" }] },
  });
  assert.equal(f.board.snapshot().session.label, "继续");
});

test("Stop calls the live agent's user cancel with keepInbox", () => {
  const f = fixture();
  f.active("草稿");
  f.agent.status = "running";
  assert.equal(f.board.stop("s1"), true);
  assert.deepEqual(f.agent.cancelCalls, [{ cause: { kind: "user" }, options: { keepInbox: true } }]);
  assert.equal(f.board.stop("s1"), false);
});

test("Send queues one command for the active browser instance, then consumes it by revision", () => {
  const f = fixture();
  f.active("发送这一句");
  assert.deepEqual(f.board.requestSend("other"), { ok: false, error: "session is not the open conversation" });
  const first = f.board.requestSend("s1");
  assert.equal(first.ok, true);
  assert.deepEqual(f.board.requestSend("s1"), { ok: false, error: "send already queued" });

  const armed = f.board.clientCommand("c1", "s1", null);
  assert.equal(armed.command, null);
  const delivered = f.board.clientCommand("c1", "s1", 0);
  assert.equal(delivered.command.kind, "send");
  assert.equal(delivered.command.sessionId, "s1");
  assert.equal(f.board.clientCommand("c1", "s1", delivered.revision).command, null);
  assert.equal(f.board.clientCommand("someone-else", "s1", 0).command, null);

  f.advance(3_001);
  f.active("发送这一句");
  assert.equal(f.board.requestSend("s1").ok, true, "same draft can be sent again after the guard expires");
  f.active("另一句");
  assert.equal(f.board.requestSend("s1").ok, true);
});

test("an empty composer cannot queue Send", () => {
  const f = fixture();
  f.active("   ");
  assert.deepEqual(f.board.requestSend("s1"), { ok: false, error: "composer is empty" });
});

test("approval is held, exposed as a full interaction, and resolves with the chosen outcome", async () => {
  const f = fixture();
  f.active("草稿");
  f.agent.status = "running";
  const abort = new AbortController();
  const waiting = f.board.holdApproval(
    { agent: { id: "s1" }, toolName: "Bash", reason: "删除临时目录", signal: abort.signal },
    () => new Promise(() => {}),
  );
  const interaction = f.board.snapshot().interaction;
  assert.equal(interaction.kind, "approval");
  assert.equal(interaction.toolName, "Bash");
  assert.equal(interaction.prompt, "删除临时目录");
  assert.equal(f.board.snapshot().waitingCount, 1);
  assert.equal(f.board.decideApproval(interaction.id, "allowed-once"), true);
  assert.equal(await waiting, "allowed-once");
  assert.equal(f.board.snapshot().interaction, undefined);
  assert.equal(f.board.decideApproval(interaction.id, "allowed-once"), false);
});

test("Ask holds all questions and only accepts a complete answer batch", async () => {
  const f = fixture();
  f.active("草稿");
  f.agent.status = "running";
  const request = {
    agent: { id: "s1" },
    questions: [
      { id: "q1", question: "选哪个？", header: "方案", options: [{ label: "甲" }, { label: "乙" }] },
      { id: "q2", question: "还要什么？", options: [{ label: "A" }, { label: "B" }], multiSelect: true },
    ],
  };
  const waiting = f.board.holdAsk(request, () => new Promise(() => {}));
  const interaction = f.board.snapshot().interaction;
  assert.equal(interaction.kind, "ask");
  assert.equal(interaction.questions.length, 2);

  assert.equal(f.board.answerAsk(interaction.id, [{ id: "q1", selected: ["甲"] }]), false);
  assert.equal(f.board.answerAsk(interaction.id, [
    { id: "q1", selected: ["甲"] },
    { id: "q2", selected: ["A", "B"] },
  ]), true);
  assert.deepEqual(await waiting, {
    answers: [
      { id: "q1", selected: ["甲"] },
      { id: "q2", selected: ["A", "B"] },
    ],
  });
  assert.equal(f.board.snapshot().interaction, undefined);
});

test("the active Session observation goes stale after fifteen seconds", () => {
  const f = fixture();
  f.active("草稿");
  assert.equal(f.board.snapshot().session.id, "s1");
  f.advance(15_001);
  assert.equal(f.board.snapshot().session, null);
  f.title.value = "恢复后的会话";
  f.active("新草稿");
  assert.equal(f.board.snapshot().session.id, "s1");
});

test("a subagent approval is passed through to other answerers untouched", async () => {
  const f = fixture();
  const child = { id: "child", header: { origin: "subagent" }, ownEvents: () => [] };
  f.ctx.sessions.get = (id) => (id === "child" ? child : f.ctx.sessions.get(id));
  f.ctx.agents.get = (id) => (id === "child" ? { id: "child", status: "running" } : f.ctx.agents.get(id));
  let called = false;
  const answer = await f.board.holdApproval(
    { agent: { id: "child" }, toolName: "Bash" },
    async () => { called = true; return "rejected"; },
  );
  assert.equal(called, true);
  assert.equal(answer, "rejected");
  assert.equal(f.board.snapshot().interaction, undefined);
});
