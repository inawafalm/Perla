// Reads a question off a terminal's screen, such as Claude Code's
// "Do you want to proceed?  1. Yes  2. No". The rules are the phone's
// (ios PerlaKit `HerdrPrompt.swift`), so both offer the same choices.
//
// Each option carries `keys`: what choosing it presses, one `hc keys` each.
// A numbered option is its digit; a list drawn without numbers (Claude Code
// 2.1's "Do you trust this folder?") is arrows to it from the highlighted
// row, then Enter.

// Plan approval ends with "ctrl+g to edit in Vim · <the plan's file>", with no Esc.
const FOOTERS = ["esc to cancel", "enter to select", "enter to confirm", "to navigate", "to edit in vim"];
const isFooter = (line) => FOOTERS.some((f) => line.toLowerCase().includes(f));
const isRule = (text) => text.length >= 3 && [...text].every((c) => "─━-╌".includes(c));
const isSolidRule = (text) => text.length >= 3 && [...text].every((c) => "─━".includes(c));
const indentOf = (line) => line.length - line.trimStart().length;

// `❯ 1. Yes` → { key: "1", title: "Yes", marked: true }.
function optionStart(trimmed) {
  const marked = /^[❯>›]/.test(trimmed);
  const text = trimmed.replace(/^[❯>›]\s*/, "");
  const match = /^(\d)\.\s*(.+)$/.exec(text);
  return match ? { key: match[1], title: match[2].trim(), marked } : null;
}

// What Claude Code adds after " · " ("Yes, and switch to auto mode · auto mode
// handles these prompts for you") goes under the option, where an explanation goes.
function option(key, title, detail, keys) {
  const dot = title.indexOf(" · ");
  if (dot >= 0) {
    detail = [title.slice(dot + 3), ...detail];
    title = title.slice(0, dot);
  }
  return { key, title, detail: detail.join(" ") || null, keys };
}

const arrows = (from, to) => Array(Math.abs(to - from)).fill(to > from ? "down" : "up");

// Reads upward from the prompt's footer. Reading from the top would pick up
// numbered lists in the transcript, and a prompt can contain divider lines.
export function parsePrompt(screen) {
  const lines = screen.replace(/\r\n/g, "\n").split("\n").map((l) => l.replace(/\s+$/, ""));
  let footer = -1;
  for (let i = lines.length - 1; i >= 0; i--) if (isFooter(lines[i])) { footer = i; break; }
  if (footer < 0) return null;
  const options = [];
  let detail = [], index = footer - 1;
  for (; index >= 0; index--) {
    const line = lines[index], trimmed = line.trim(), start = optionStart(trimmed);
    if (start) {
      options.unshift(option(start.key, start.title, detail, [start.key]));
      detail = [];
      if (start.key === "1") break;
    } else if (!trimmed || isRule(trimmed) || isFooter(line)) {
      // Blanks, dividers and a wrapped footer sit between the options and the footer.
    } else if (line.startsWith(" ")) {
      detail.unshift(trimmed);
    } else break;
  }
  if (!options.length || options[0].key !== "1") return unnumbered(lines, footer);
  // The question is the block of text just above option one.
  const parts = [];
  let indent = null;
  for (let i = index - 1; i >= 0; i--) {
    const text = lines[i], trimmed = text.trim();
    if (!trimmed || isRule(trimmed)) { if (parts.length) break; continue; }
    // A command being asked about is indented differently from its question.
    const lineIndent = indentOf(text);
    if (indent !== null && indent !== lineIndent) break;
    indent = lineIndent;
    parts.unshift(trimmed);
  }
  return { question: parts.join(" ") || null, options };
}

// A list drawn without numbers: the highlighted row starts with ❯, and the
// others line up with its text. Lines indented further explain the row above.
function unnumbered(lines, footer) {
  let bottom = footer - 1;
  while (bottom >= 0 && (!lines[bottom].trim() || isFooter(lines[bottom]))) bottom--;
  let top = bottom;
  while (top > 0 && lines[top - 1].trim()) top--;
  if (bottom <= top) return null;

  let markRow = -1;
  for (let row = bottom; row >= top; row--) if (/^[❯›] /.test(lines[row].trim())) { markRow = row; break; }
  if (markRow < 0) return null;
  const markLine = lines[markRow];
  const afterMark = markLine.trimStart().slice(1);
  const column = markLine.length - afterMark.length + indentOf(afterMark);

  const rows = [];
  let start = bottom;
  for (let row = bottom; row >= top; row--) {
    const line = lines[row], trimmed = line.trim(), isMark = row === markRow, indent = indentOf(line);
    if (isMark || indent === column) {
      rows.unshift({ title: isMark ? afterMark.trim() : trimmed, detail: [], marked: isMark });
    } else if (indent > column && (rows.length || row === bottom)) {
      if (!rows.length) return null;
      rows[0].detail.unshift(trimmed);
    } else break;
    start = row;
  }
  // Lines that start "2." are a numbered list whose first choice scrolled away.
  const marked = rows.findIndex((r) => r.marked);
  if (rows.length < 2 || marked < 0 || rows.some((r) => optionStart(r.title))) return null;
  const options = rows.map((r, i) => option(String(i + 1), r.title, r.detail, [...arrows(marked, i), "enter"]));

  // The question is the nearest paragraph above that asks something, else the nearest one.
  const paragraphs = [];
  let current = [];
  for (let row = start - 1; row >= 0; row--) {
    const trimmed = lines[row].trim();
    if (isSolidRule(trimmed)) break;
    if (!trimmed || isRule(trimmed)) {
      if (current.length) { paragraphs.push(current.join(" ")); current = []; }
    } else current.unshift(trimmed);
  }
  if (current.length) paragraphs.push(current.join(" "));
  return { question: paragraphs.find((p) => p.includes("?")) ?? paragraphs[0] ?? null, options };
}
