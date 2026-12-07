// This Mac at a glance, and the devices using it: what Perla on an iPhone
// or iPad sees, shown here too. The numbers come from the Perla agent, the
// part of this app that serves those devices.
import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { exec, run, theme } from "herdr";

const EVERY = 5000;
const gigabytes = (bytes) => `${(bytes / 1073741824).toFixed(1)} GB`;
const megabytes = (bytes) => bytes >= 1073741824 ? gigabytes(bytes) : `${Math.round(bytes / 1048576)} MB`;
const percent = (fraction) => `${Math.round(Math.min(Math.max(fraction, 0), 1) * 100)}%`;

// Each device once, by address, with what it's doing: the agent lists phones,
// the one watching the screen and those using terminals separately.
function people(devices) {
  const found = new Map();
  const add = (d, key) => {
    if (!d) return;
    const id = d.address || d.name;
    if (!found.has(id)) found.set(id, { name: d.name, address: d.address, connected: false, watching: false, terminals: false });
    const entry = found.get(id);
    entry.name = d.name || entry.name;
    entry[key] = true;
  };
  for (const d of Array.isArray(devices?.phones) ? devices.phones : []) add(d, "connected");
  add(devices?.viewer, "watching");
  for (const d of Array.isArray(devices?.herdrLinks) ? devices.herdrLinks : []) add(d, "terminals");
  return [...found.values()];
}

function doing(d) {
  const what = [];
  if (d.watching) what.push("Watching the screen");
  if (d.terminals) what.push("Using terminals");
  return what.length ? what.join(" · ") : "Connected";
}

export default class Mac extends View {
  init(_props, cx) {
    this.snapshot = null;
    this.problem = null;
    this.busy = false;
    cx.timer.every(EVERY, (cx) => this.refresh(cx));
    this.refresh(cx);
  }

  refresh(cx) {
    if (this.busy) return;
    this.busy = true;
    cx.spawn(async (cx) => {
      try {
        const r = await exec("perladev-agent", ["snapshot"], { timeout: 15000 });
        const snapshot = JSON.parse(r.stdout || "{}");
        if (snapshot.status) { this.snapshot = snapshot; this.problem = null; }
        else this.problem = "The Perla agent isn't answering. Quit and reopen the app to start it.";
      } catch (e) {
        this.problem = String(e).includes("not found")
          ? "The Perla agent isn't installed, so phones can't connect to this Mac."
          : "This Mac's details couldn't be read.";
      }
      this.busy = false;
      cx.notify();
    });
  }

  render() {
    const t = theme(), s = this.snapshot;
    const heading = (text) => div().pt(14).pb(6).text_size(11).font_semibold().text_color(t.dim).child(text.toUpperCase());
    const row = (id, left, right, tone) => h_flex().id(id).h(26).px(8).gap(8).items_center().rounded(6).hover((st) => st.bg(t.hover))
      .child(div().flex_1().min_w(0).truncate().child(left))
      .child(div().flex_none().text_color(tone ?? t.muted).child(right));
    const meter = (label, fraction, detail) => v_flex().gap(4).py(5).px(8)
      .child(h_flex().justify_between().child(div().child(label)).child(div().text_color(t.muted).child(detail)))
      .child(div().h(4).w_full().rounded(2).bg(t.raised)
        .child(div().h(4).rounded(2).bg(fraction > 0.85 ? t.blocked : t.accent).w(`${Math.round(Math.min(Math.max(fraction, 0), 1) * 100)}%`)));
    const empty = (text) => div().px(8).py(4).text_color(t.dim).child(text);
    const button = (id, label, action) => div().id(id).h(26).px(10).flex().items_center().rounded(6).border(1).border_color(t.border)
      .text_color(t.foreground).hover((st) => st.bg(t.hover)).on_click(action).child(label);

    const root = v_flex().id("mac-root").size_full().bg(t.surface).px(8).pb(12).text_size(12.5).text_color(t.foreground).overflow_y_scrollbar();
    if (!s) return root.child(heading("This Mac")).child(empty(this.problem ?? "Reading this Mac…"));

    const status = s.status, devices = people(s.devices);
    const memory = status.memoryTotal ? status.memoryUsed / status.memoryTotal : 0;
    const disk = status.diskTotal ? 1 - status.diskFree / status.diskTotal : 0;
    return root
      .when(Boolean(this.problem), (el) => el.child(div().mt(8).p(8).rounded(6).bg(t.raised).text_color(t.blocked).child(this.problem)))
      .child(heading(status.hostname || "This Mac"))
      .when(status.cpuUsage !== undefined && status.cpuUsage !== null, (el) => el.child(meter("CPU", status.cpuUsage, percent(status.cpuUsage))))
      .child(meter("Memory", memory, `${gigabytes(status.memoryUsed)} of ${gigabytes(status.memoryTotal)}`))
      .child(meter("Disk", disk, `${gigabytes(status.diskFree)} free`))
      .when(status.battery !== undefined && status.battery !== null, (el) => el.child(meter("Battery", status.battery / 100, `${status.battery}%`)))

      .child(heading("Devices"))
      .children(devices.length
        ? devices.map((d, i) => row(`device-${i}`, d.name || d.address || "A device", doing(d), d.watching ? t.ansi2 : d.terminals ? t.working : t.done))
        : [empty("No iPhone or iPad is connected.")])
      .child(h_flex().px(8).pt(6).child(button("pair", "Pair iPhone or iPad…", () => run("app.settings", { section: "phone" }))))

      .child(heading("Busiest processes"))
      .children(s.processes.length
        ? s.processes.map((p) => row(`process-${p.pid}`, p.name, `${p.cpu.toFixed(0)}%  ·  ${megabytes(p.memory)}`))
        : [empty("Nothing to show.")])

      .child(heading("Dev servers"))
      .children(s.ports.length
        ? s.ports.map((p) => row(`port-${p.port}`, `${p.process}`, `:${p.port}`))
        : [empty("Nothing is listening.")])

      .child(heading("Open apps"))
      .children(s.apps.map((a) => row(`app-${a.pid}`, a.name, a.isActive ? "In front" : a.isHidden ? "Hidden" : "")));
  }
}
