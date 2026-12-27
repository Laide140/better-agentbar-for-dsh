import test from "node:test";
import assert from "node:assert/strict";
import { contentDisplay, graphemes, titleDisplay, truncate, weightedLength } from "../lib/display.js";

test("session title keeps ten weighted units and marks truncation", () => {
  assert.equal(titleDisplay("ABCDEFGHIJ"), "ABCDEFGHIJ");
  assert.equal(titleDisplay("a".repeat(20)), "a".repeat(20));
  assert.equal(titleDisplay("a".repeat(21)), "a".repeat(20) + "...");
  assert.equal(titleDisplay("甲".repeat(11)), "甲".repeat(10) + "...");
  assert.equal(titleDisplay("  今天  做触控栏插件  "), "今天 做触控栏插件");
  assert.equal(titleDisplay(""), "未命名");
});

test("idle content keeps the first thirty weighted units", () => {
  assert.equal(contentDisplay("甲".repeat(30), "idle"), "甲".repeat(30));
  assert.equal(contentDisplay("甲".repeat(31), "idle"), "甲".repeat(30) + "...");
  assert.equal(contentDisplay("a".repeat(60), "idle"), "a".repeat(60));
  assert.equal(contentDisplay("a".repeat(61), "idle"), "a".repeat(60) + "...");
  assert.equal(contentDisplay("a".repeat(30) + "甲".repeat(15), "idle"), "a".repeat(30) + "甲".repeat(15));
  assert.equal(contentDisplay("a".repeat(30) + "甲".repeat(16), "idle"), "a".repeat(30) + "甲".repeat(15) + "...");
  assert.equal(contentDisplay("短内容", "idle"), "短内容");
  assert.equal(contentDisplay("", "idle"), "输入框为空");
});

test("busy content keeps the last thirty weighted units and adds dots after it", () => {
  assert.equal(contentDisplay("a".repeat(61), "busy"), "a".repeat(60) + "...");
  assert.equal(contentDisplay("a".repeat(60), "busy"), "a".repeat(60));
  assert.equal(contentDisplay("甲".repeat(31), "busy"), "甲".repeat(30) + "...");
  assert.equal(contentDisplay("", "busy"), "正在处理");
});

test("newlines and repeated spaces collapse for the one-line Touch Bar", () => {
  assert.equal(contentDisplay("第一行\n\n第二行\t结束", "idle"), "第一行 第二行 结束");
});

test("emoji grapheme counts as one character", () => {
  assert.equal(graphemes("👨‍👩‍👧‍👦a").length, 2);
  assert.equal(truncate("👨‍👩‍👧‍👦bcdef", 2), "👨‍👩‍👧‍👦bc...");
});

test("ASCII half-width characters count 0.5 and CJK counts 1", () => {
  assert.equal(weightedLength("abc"), 1.5);
  assert.equal(weightedLength("a甲"), 1.5);
  assert.equal(weightedLength("，"), 1);
  assert.equal(weightedLength("0.5元"), 2.5);
});
