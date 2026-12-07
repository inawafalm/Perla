// The green dot's popover: who is watching this Mac's screen, for how long, and
// Stop Stream. The tab bar opens it and keeps the viewer current in shared().

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { exec, shared, setShared, props, closeOverlay, theme } from "herdr";

const VIEWER = "perla.viewer";

function live(sinceSeconds) {
  const total = Math.max(0, Math.floor(Date.now() / 1000 - sinceSeconds));
  const m = Math.floor(total / 60), s = total % 60;
  if (m >= 60) return `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, "0")}m`;
  return m > 0 ? `${m}m ${String(s).padStart(2, "0")}s` : `${s}s`;
}

export default class LiveStream extends View {
  init(_props, cx) {
    this.stopping = false;
    this.failed = false;
    // The clock on the popover; it goes by itself when the stream ends.
    cx.timer.every(1000, (cx) => {
      if (shared(VIEWER)) cx.notify();
      else closeOverlay(props().overlay);
    });
  }

  stop(cx) {
    if (this.stopping) return;
    this.stopping = true;
    this.failed = false;
    cx.notify();
    cx.spawn(async (cx) => {
      try {
        const r = await exec("perladev-agent", ["stop-stream"], { timeout: 10000 });
        if (r.code !== 0) throw new Error(r.stderr);
        setShared(VIEWER, null);
        closeOverlay(props().overlay);
      } catch {
        this.stopping = false;
        this.failed = true;
        cx.notify();
      }
    });
  }

  render() {
    const t = theme();
    const viewer = shared(VIEWER);
    if (!viewer) return div().id("live-stream");
    return v_flex()
      .id("live-stream")
      .w_full()
      .min_h(0)
      .p(14)
      .gap(10)
      .bg(t.popover)
      .text_size(12.8)
      .child(
        v_flex()
          .gap(4)
          .child(h_flex().gap(7).items_center().child(div().size(8).rounded(4).flex_none().bg("#30d158")).child(div().min_w(0).truncate().font_semibold().text_size(13).text_color(t.foreground).child(`Live stream to ${viewer.name || viewer.address}`)))
          .child(div().pl(15).text_size(12).text_color(t.dim).child(`Live for ${live(viewer.since)}`)),
      )
      .when(this.failed, (el) => el.child(div().text_size(12).text_color(t.blocked).child("Couldn't stop the stream. Try again.")))
      .child(
        h_flex()
          .id("stop-stream")
          .justify_center()
          .h(30)
          .items_center()
          .rounded(7)
          .border_1()
          .border_color(t.border)
          .bg(t.raised)
          .text_size(13)
          .text_color(t.blocked)
          .cursor_pointer()
          .hover((s) => s.bg(t.hover))
          .on_click((_e, cx) => this.stop(cx))
          .child(this.stopping ? "Stopping…" : "Stop Stream"),
      );
  }
}
