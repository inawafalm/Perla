// Agents waiting on you, with their question and its choices as buttons, so
// answering doesn't mean finding the terminal first.
import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { agents, hc, run, theme } from "herdr";
import { parsePrompt } from "./prompt.js";

// The tab bar sizes this block (it is always drawn; this one isn't while empty): keep CARD and MAX in step with it.
const EVERY = 1500, CARD = 78, MAX = 3;

export default class Answers extends View {
  init(_props, cx) {
    this.prompts = {};   // address -> { question, options }
    this.sent = {};      // address -> when a choice was sent, until the agent moves on
    this.reading = false;
    cx.timer.every(EVERY, (cx) => this.read(cx));
    this.read(cx);
  }

  waiting() {
    return agents().filter((a) => a.status === "blocked");
  }

  // Only blocked agents are read, and only while there are some.
  read(cx) {
    const list = this.waiting();
    for (const address of Object.keys(this.prompts)) if (!list.some((a) => a.address === address)) delete this.prompts[address];
    for (const address of Object.keys(this.sent)) if (!list.some((a) => a.address === address) || Date.now() - this.sent[address] > 8000) delete this.sent[address];
    if (!list.length || this.reading) return;
    this.reading = true;
    cx.spawn(async (cx) => {
      for (const a of list) {
        try {
          const r = await hc(["read", a.address]);
          const prompt = r.code === 0 ? parsePrompt(r.stdout) : null;
          if (prompt) this.prompts[a.address] = prompt; else delete this.prompts[a.address];
        } catch { /* The terminal went away; the next list drops it. */ }
      }
      this.reading = false;
      cx.notify();
    });
  }

  answer(a, option, cx) {
    this.sent[a.address] = Date.now();
    cx.spawn(async (cx) => {
      // One key at a time: Claude Code takes an arrow and Enter read together as neither.
      try { for (const key of option.keys ?? [option.key]) await hc(["keys", a.address, key]); } catch { delete this.sent[a.address]; }
      cx.notify();
    });
    cx.notify();
  }

  render() {
    const t = theme();
    const list = this.waiting().slice(0, MAX);
    const card = (a) => {
      const prompt = this.prompts[a.address];
      const name = a.program?.name || "An agent";
      const where = [a.space_name, /^\d+$/.test(a.tab_name ?? "") ? null : a.tab_name].filter(Boolean).join(" / ");
      const choice = (o) => div().id(`answer-${a.address}-${o.key}`).h(26).px(10).max_w(260).flex().items_center().flex_none().rounded(6)
        .border(1).border_color(t.border).bg(o.key === "1" ? t.solid : t.raised).text_color(o.key === "1" ? t.solid_foreground : t.foreground)
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .on_click((_e, cx) => this.answer(a, o, cx))
        .child(div().truncate().child(`${o.key}. ${o.title}`));
      const open = div().id(`open-${a.address}`).h(26).px(10).flex().items_center().flex_none().rounded(6).text_color(t.muted)
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .on_click(() => run("agent.focus", { terminal: a.address }))
        .child(prompt ? "Show" : "Go to it");
      return v_flex().h(CARD - 8).px(12).py(8).gap(6).rounded(8).bg(t.surface).border(1).border_color(t.blocked)
        .child(h_flex().gap(8).items_center()
          .child(div().size(6).rounded(3).flex_none().bg(t.blocked))
          .child(div().flex_none().font_semibold().child(`${name} needs you`))
          .when(Boolean(where), (el) => el.child(div().flex_none().text_color(t.dim).child(where)))
          .child(div().flex_1().min_w(0).truncate().text_color(t.muted).child(prompt?.question ?? "It's waiting for an answer in its terminal.")))
        .child(this.sent[a.address]
          ? div().h(26).flex().items_center().text_color(t.muted).child("Answer sent…")
          : h_flex().gap(6).items_center().overflow_x_scrollbar()
            .children((prompt?.options ?? []).map(choice))
            .child(open));
    };
    return v_flex().id("answers-root").size_full().px(8).pt(8).gap(8).bg(t.canvas).text_size(12.5).text_color(t.foreground)
      .children(list.map(card));
  }
}
