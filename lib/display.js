/** Human-facing truncation rules shared by the Touch Bar state document and tests. */

export const TITLE_LIMIT = 10;
export const CONTENT_LIMIT = 30;

const segmenter = typeof Intl !== "undefined" && typeof Intl.Segmenter === "function"
  ? new Intl.Segmenter("zh", { granularity: "grapheme" })
  : null;

export function normalizeText(value) {
  return String(value ?? "").replace(/\s+/gu, " ").trim();
}

export function graphemes(value) {
  const text = normalizeText(value);
  return segmentText(text);
}

function segmentText(text) {
  if (segmenter !== null) {
    return Array.from(segmenter.segment(text), (part) => part.segment);
  }
  return Array.from(text);
}

/** ASCII half-width characters take half the display budget of CJK/full-width. */
export function graphemeWeight(part) {
  const scalars = Array.from(part, (char) => char.codePointAt(0));
  return scalars.length === 1 && scalars[0] >= 0x20 && scalars[0] <= 0x7e ? 0.5 : 1;
}

/** Weighted width of raw text (whitespace retained), in CJK-character units. */
export function weightedLength(value) {
  return segmentText(String(value ?? "")).reduce((sum, part) => sum + graphemeWeight(part), 0);
}

/**
 * Keep graphemes up to a weighted display budget: an ASCII English character
 * costs 0.5, while a Chinese/full-width character or emoji costs 1. Truncation
 * is marked with three ASCII dots at the end (not counted in the budget).
 * `fromEnd` is used for a live reply, where the newest words are the useful ones.
 */
export function truncate(value, limit, fromEnd = false) {
  const chars = graphemes(value);
  const total = chars.reduce((sum, part) => sum + graphemeWeight(part), 0);
  if (total <= limit + 1e-9) return chars.join("");
  const kept = [];
  let used = 0;
  if (fromEnd) {
    for (let index = chars.length - 1; index >= 0; index -= 1) {
      const weight = graphemeWeight(chars[index]);
      if (used + weight > limit + 1e-9) break;
      kept.push(chars[index]);
      used += weight;
    }
    kept.reverse();
  } else {
    for (const part of chars) {
      const weight = graphemeWeight(part);
      if (used + weight > limit + 1e-9) break;
      kept.push(part);
      used += weight;
    }
  }
  return kept.join("") + "...";
}

export function titleDisplay(title) {
  const normalized = normalizeText(title);
  return normalized === "" ? "未命名" : truncate(normalized, TITLE_LIMIT);
}

export function contentDisplay(text, mode) {
  const normalized = normalizeText(text);
  if (normalized === "") return mode === "busy" ? "正在处理" : "输入框为空";
  return truncate(normalized, CONTENT_LIMIT, mode === "busy");
}
