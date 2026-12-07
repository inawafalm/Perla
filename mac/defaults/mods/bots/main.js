// Your bots, here in the window: who they are, what each is doing, and the
// chat with one. Shown twice: a short list in the sidebar under Agents
// (props.sidebar), and the panel beside Files and Changes with the full list
// and the chat. A row in the sidebar opens that bot's chat in the panel. A bot is an agent with its own folder, personality and
// memory (~/Perla/bots); the Perla agent keeps the bots and their chats, and
// Perla on an iPhone shows the same ones.
import { View, div } from "gpui-kit";
import { v_flex, h_flex, InputState, Input, TextView } from "gpui-base";
import { exec, run, theme, shared, setShared, props, layout } from "herdr";

function find(node, id) {
  if (node?.id === id) return node;
  for (const child of node?.children ?? []) {
    const found = find(child, id);
    if (found) return found;
  }
  return null;
}

// The sidebar's rail goes by its width, as in the agents list.
const narrow = () => (find(layout(), "sidebar")?.size?.px ?? Infinity) < 160;
// The most bots the sidebar shows before it scrolls.
const SIDE_ROWS = 6;

// The chat that's open, kept so the panel comes back to it.
const OPEN = "bots.open";

const EVERY = 4000;
const SPIN = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
// The colors a bot's initial sits on, the same ones as on the phone.
const COLORS = ["#2BB3A3", "#E8875B", "#5B8DEF", "#B07CE8", "#E0B341", "#E36A8A", "#5FB86A", "#7A8BA6"];
const STATES = { asleep: "Asleep", idle: "Here", working: "Working…", needsYou: "Needs you in its terminal" };

function color(name) {
  let hash = 5381;
  for (const c of name) hash = (Math.imul(hash, 33) + c.codePointAt(0)) >>> 0;
  return COLORS[hash % COLORS.length];
}

// "now", "4m", "2h", "3d", from seconds since 1970.
function age(seconds) {
  const s = Math.max(0, Date.now() / 1000 - seconds);
  return s < 60 ? "now" : s < 3600 ? `${Math.floor(s / 60)}m` : s < 86400 ? `${Math.floor(s / 3600)}h` : `${Math.floor(s / 86400)}d`;
}

const clock = (seconds) => new Date(seconds * 1000).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
const projects = (bot) => (bot.projects ?? []).map((p) => p.split("/").pop()).join(", ");
// A message's words, with the command it asks to run under them: that's answered on the phone.
const said = (message) => [message.text || (message.image ? "Picture" : ""), message.command ? "Wants to run:\n`" + message.command + "`" : ""].filter(Boolean).join("\n\n");

export default class Bots extends View {
  init(_props, cx) {
    this.bots = null;
    this.problem = null;
    this.open = shared(OPEN) ?? null;   // the bot whose chat is showing
    this.chat = [];         // its messages, oldest first
    this.chatOf = null;     // which bot `chat` belongs to, and its newest message when read
    this.chatLast = null;
    this.sending = [];      // what you wrote that the agent hasn't confirmed yet
    this.naming = false;
    this.busy = false;
    this.compose = InputState.new({ placeholder: "Message" });
    this.compose.on("submit", (_e, cx) => this.send(cx));
    this.name = InputState.new({ placeholder: "Its name, such as Luna" });
    this.name.on("submit", (_e, cx) => this.create(cx));
    cx.timer.every(EVERY, (cx) => this.refresh(cx));
    this.refresh(cx);
  }

  async agent(args, timeout = 15000) {
    const r = await exec("perladev-agent", args, { timeout });
    return JSON.parse(r.stdout || "{}");
  }

  refresh(cx) {
    if (this.busy) { this.again = true; return; }
    this.busy = true;
    cx.spawn(async (cx) => {
      try {
        const answer = await this.agent(["bots"]);
        if (Array.isArray(answer.bots)) { this.bots = answer.bots; this.problem = null; }
        else this.problem = "The Perla agent isn't answering. Quit and reopen the app to start it.";
        // The open chat is read again only when its newest message changed.
        const bot = props()?.sidebar ? null : this.bots?.find((b) => b.id === this.open);
        if (bot && (this.chatOf !== bot.id || this.chatLast !== (bot.last?.id ?? null))) await this.read(bot);
      } catch (e) {
        this.problem = String(e).includes("not found")
          ? "The Perla agent isn't installed, so there are no bots on this Mac."
          : "The bots couldn't be read.";
      }
      this.busy = false;
      cx.notify();
      // Asked for while this one ran, such as another chat being opened.
      if (this.again) { this.again = false; this.refresh(cx); }
    });
  }

  // Reads a bot's chat, and says it's been read.
  async read(bot) {
    const answer = await this.agent(["bot-chat", bot.id, "80"]);
    if (!Array.isArray(answer.messages)) return;
    this.chat = answer.messages;
    this.chatOf = bot.id;
    this.chatLast = bot.last?.id ?? null;
    const have = new Set(this.chat.map((m) => m.text));
    this.sending = this.sending.filter((text) => !have.has(text));
    if (bot.unread > 0) exec("perladev-agent", ["bot-read", bot.id], { timeout: 10000 }).catch(() => {});
  }

  // Which chat is showing is shared, so the sidebar's rows can choose it too; render picks it up.
  show(id, cx) {
    setShared(OPEN, id);
    cx.notify();
  }

  send(cx) {
    const text = this.compose.value().trim(), id = this.open;
    if (!text || !id) return;
    this.compose.set_value("");
    this.sending.push(text);
    cx.notify();
    cx.spawn(async (cx) => {
      try {
        const answer = await this.agent(["bot-send", id, text], 70000);
        if (answer.error) this.problem = answer.error;
      } catch (_e) {
        this.problem = "That didn't reach the Perla agent.";
      }
      this.chatLast = undefined;   // read the chat again
      this.refresh(cx);
    });
  }

  create(cx) {
    const name = this.name.value().trim();
    if (!name) return;
    this.name.set_value("");
    this.naming = false;
    cx.notify();
    cx.spawn(async (cx) => {
      try {
        const answer = await this.agent(["bot-new", name]);
        if (answer.error) this.problem = answer.error;
        else if (answer.bot) { this.bots = [answer.bot, ...(this.bots ?? [])]; this.show(answer.bot.id, cx); }
      } catch (_e) {
        this.problem = "The bot couldn't be made.";
      }
      cx.notify();
    });
  }

  avatar(bot, size) {
    return div().size(size).flex_none().flex().items_center().justify_center().rounded(size / 2).bg(color(bot.name))
      .text_size(size * 0.46).font_semibold().text_color("#ffffff").child(bot.name.slice(0, 1).toUpperCase());
  }

  // What's new with a bot, at the end of its row: stuck, unread, or working.
  mark(t, bot) {
    if (bot.state === "needsYou") return div().size(8).rounded(4).bg(t.blocked);
    if (bot.unread > 0) return div().px(6).h(16).flex().items_center().rounded(8).bg(t.done).text_size(10.5).font_semibold().text_color("#ffffff").child(String(bot.unread));
    if (bot.state === "working") return div().text_color(t.working).frames(SPIN, 90).child(SPIN[0]);
    return div();
  }

  field(t, state) {
    return Input.new(state).h(32).px(10).rounded(8).border_1().border_color(t.input).bg(t.background).text_size(12.5).text_color(t.foreground);
  }

  button(t, id, label, action) {
    return div().id(id).h(24).px(8).flex().flex_none().items_center().rounded(6).text_size(12).text_color(t.muted).cursor_pointer()
      .hover((s) => s.bg(t.hover).text_color(t.foreground)).on_click(action).child(label);
  }

  list(t) {
    const bots = this.bots ?? [];
    const row = (bot) => {
      const last = bot.last;
      const words = last ? (last.from === "you" ? `You: ${said(last)}` : said(last)).replace(/\s+/g, " ") : bot.about || "Say hello";
      return h_flex().id(`bot-${bot.id}`).h(46).px(8).gap(9).items_center().rounded(8).cursor_pointer()
        .hover((s) => s.bg(t.hover)).on_click((_e, cx) => this.show(bot.id, cx))
        .child(this.avatar(bot, 28))
        .child(v_flex().flex_1().min_w(0)
          .child(h_flex().gap(6).items_center()
            .child(div().flex_none().font_medium().child(bot.name))
            .child(div().flex_1().min_w(0).truncate().text_size(11.5).text_color(t.dim).child(projects(bot))))
          .child(div().truncate().text_size(11.5).text_color(t.muted).child(words)))
        .when(Boolean(last), (el) => el.child(div().flex_none().text_size(11.5).text_color(t.dim).child(age(last.date))))
        .child(div().flex_none().w(20).flex().justify_end().child(this.mark(t, bot)));
    };
    return v_flex().id("bots-list").size_full().bg(t.surface).px(8).pb(12).text_size(12.5).text_color(t.foreground).overflow_y_scrollbar()
      .child(h_flex().pt(12).pb(6).px(8).items_center()
        .child(div().flex_1().text_size(11).font_semibold().text_color(t.dim).child("BOTS"))
        .child(this.button(t, "new-bot", this.naming ? "Cancel" : "+ New", (_e, cx) => {
          this.naming = !this.naming;
          if (this.naming) cx.timer.after(50, () => this.name.focus());
          cx.notify();
        })))
      .when(this.naming, (el) => el.child(v_flex().px(8).pb(10).gap(6)
        .child(this.field(t, this.name))
        .child(div().text_size(11.5).text_color(t.dim).child("Return makes it, with Claude Code as its brain. Its personality and projects are set in Perla on your iPhone, or in its SOUL.md."))))
      .when(Boolean(this.problem), (el) => el.child(div().mx(8).mb(8).p(8).rounded(6).bg(t.raised).text_color(t.blocked).child(this.problem)))
      .children(bots.map(row))
      .when(this.bots !== null && bots.length === 0 && !this.naming, (el) => el.child(div().px(8).py(4).text_color(t.dim)
        .child("No bots yet. A bot is an agent with its own memory that you message like a person. New makes one.")))
      .when(this.bots === null && !this.problem, (el) => el.child(div().px(8).py(4).text_color(t.dim).child("Reading your bots…")));
  }

  bubble(t, bot, message, index) {
    if (message.from === "perla") {
      return div().px(24).py(4).text_size(11.5).text_color(t.dim).child(message.text);
    }
    const mine = message.from === "you";
    const body = mine
      ? div().child(message.text)
      // What a bot writes may be markdown, and is worth selecting and copying.
      : TextView.markdown(`m-${message.id ?? index}`, said(message)).selectable(true);
    return v_flex().w_full().py(3).when(mine, (el) => el.items_end()).when(!mine, (el) => el.items_start())
      .child(div().max_w(290).px(10).py(7).rounded(12).bg(mine ? t.selection : t.raised).text_color(t.foreground).child(body))
      .child(div().px(4).pt(2).text_size(10.5).text_color(t.dim)
        .child([message.voice ? (mine ? "voice note" : "voice message") : null, message.image ? "picture, on your phone" : null,
          message.choices ? "answer on your phone" : null, message.date ? clock(message.date) : "sending…"].filter(Boolean).join(" · ")));
  }

  conversation(t, bot) {
    const stuck = bot.state === "needsYou";
    const messages = [...this.chat, ...this.sending.map((text) => ({ from: "you", text }))];
    // Newest first in a column that runs upward, so the chat opens on its last message.
    return v_flex().id("bot-chat").size_full().bg(t.surface).text_size(12.5).text_color(t.foreground)
      .child(h_flex().h(44).px(8).gap(8).flex_none().items_center().border_b(1).border_color(t.border)
        .child(this.button(t, "back", "‹ Bots", (_e, cx) => this.show(null, cx)))
        .child(this.avatar(bot, 24))
        .child(v_flex().flex_1().min_w(0)
          .child(div().truncate().font_semibold().child(bot.name))
          .child(div().truncate().text_size(11).text_color(stuck ? t.blocked : t.dim)
            .child([STATES[bot.state] ?? bot.state, bot.access === "readOnly" ? "read only" : null, projects(bot)].filter(Boolean).join(" · "))))
        .when(Boolean(bot.terminal), (el) => el.child(this.button(t, "terminal", stuck ? "Open" : "Watch", () => run("terminal.peek", { terminal: bot.terminal })))))
      .child(v_flex().id("bot-messages").flex_1().min_h(0).px(10).py(8).flex_col_reverse().overflow_y_scrollbar()
        .children(messages.map((m, i) => this.bubble(t, bot, m, i)).reverse())
        .when(messages.length === 0, (el) => el.child(div().py(8).text_color(t.dim).child(`Say something to ${bot.name}. The first message wakes it.`))))
      .when(Boolean(this.problem), (el) => el.child(div().mx(10).mb(6).p(8).rounded(6).bg(t.raised).text_color(t.blocked).child(this.problem)))
      .child(div().flex_none().p(10).border_t(1).border_color(t.border).child(this.field(t, this.compose)));
  }

  // The sidebar's list: every bot and what it's doing. A row opens its chat in the panel.
  side(t) {
    const bots = this.bots ?? [];
    const collapsed = narrow();
    // As tall as its bots, so an empty list takes a line and a long one scrolls.
    const rows = Math.min(bots.length, SIDE_ROWS);
    const room = collapsed ? (rows ? rows * 30 + 9 : 0) : 41 + Math.max(rows, 1) * 30 + 8;
    const block = find(layout(), "bots-list");
    if (block && (block.size?.px ?? -1) !== room) run("layout.resize", { id: "bots-list", px: room });
    const panel = find(layout(), "panel"), body = find(layout(), "panel-body");
    const showing = panel && !panel.hidden && body?.active === "bots" ? shared(OPEN) ?? null : undefined;
    const openChat = (id) => {
      setShared(OPEN, id);
      run("layout.select", { stack: "panel-body", child: "bots" });
      run("layout.show", { id: "panel" });
    };
    const row = (bot) => collapsed
      ? h_flex().id(`sb-${bot.id}`).h(30).flex_none().items_center().justify_center().cursor_pointer()
        .hover((s) => s.bg(t.hover)).on_click(() => openChat(bot.id)).tooltip(bot.name).child(this.avatar(bot, 20))
      : h_flex().id(`sb-${bot.id}`).px(8).h(30).flex_none().rounded(8).items_center().gap(9).cursor_pointer()
        .when(showing === bot.id, (el) => el.bg(t.selected))
        .hover((s) => s.bg(t.hover)).on_click(() => openChat(bot.id))
        .child(this.avatar(bot, 18))
        .child(h_flex().flex_1().min_w(0).gap(5).items_center()
          .child(div().min_w(0).max_w(120).truncate().text_color(bot.state === "asleep" ? t.muted : t.foreground).child(bot.name))
          .when(Boolean(projects(bot)), (el) => el.child(div().flex_1().min_w(0).truncate().text_color(t.dim).child(`\u00b7 ${projects(bot)}`))))
        .when(bot.state === "asleep" && !bot.unread, (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child("asleep")))
        .child(this.mark(t, bot));
    return v_flex().size_full().min_h(0).bg(t.chrome).border_t(1).border_color(t.border).text_size(13)
      .when(!collapsed, (el) => el.child(h_flex().px(16).h(41).pt(14).pb(5).flex_none().items_center().justify_between()
        .child(div().text_size(11.5).font_medium().text_color(t.dim).child("Bots"))
        .child(div().id("sb-all").text_size(14).text_color(t.dim).cursor_pointer().hover((s) => s.text_color(t.foreground))
          .tooltip("All bots, and a new one").on_click(() => openChat(null)).child("+"))))
      .child(v_flex().id("sb-bots").flex_1().min_h(0).px(collapsed ? 0 : 8).overflow_y_scrollbar()
        .children(bots.map(row))
        .when(bots.length === 0 && !collapsed, (el) => el.child(div().px(8).h(30).flex().items_center().text_size(12).text_color(t.dim)
          .child(this.bots === null ? (this.problem ? "Perla's agent isn't answering." : "Reading your bots…") : "No bots yet. + makes one."))));
  }

  render(cx) {
    const t = theme();
    if (props()?.sidebar) return this.side(t);
    // The sidebar, or this panel's own rows, said which chat to show.
    const want = shared(OPEN) ?? null;
    if (want !== this.open) {
      this.open = want;
      if (this.chatOf !== want) { this.chat = []; this.sending = []; }
      if (want) cx.timer.after(50, () => this.compose.focus());
      this.refresh(cx);
    }
    const bot = this.open ? this.bots?.find((b) => b.id === this.open) : null;
    return bot ? this.conversation(t, bot) : this.list(t);
  }
}
