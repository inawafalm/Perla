//! Perla in the menu bar: a status item that shows the app is running, turns
//! green while a phone watches this Mac's screen, and carries a dot while an
//! agent needs the person. Its menu opens the window, jumps to an agent, stops
//! the stream, turns phone access on or off, and quits.
//!
//! Native AppKit through objc2 (already in the build through GPUI), in this
//! process: the item lives exactly as long as the app, reads the agents the
//! window publishes without asking anyone, and acts through the same requests
//! as the app's own menu. The phone's side comes from the Perla agent's own
//! commands (`live`, `phone-settings`), polled off the main thread.

use std::cell::RefCell;
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Duration, Instant};

use gpui::{App, AsyncApp};
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObject, NSObjectProtocol, ProtocolObject};
use objc2::{AnyThread, MainThreadMarker, Message, MainThreadOnly, define_class, msg_send, sel};
use objc2_app_kit::{
    NSApplication, NSCellImagePosition, NSColor, NSControlStateValueOff, NSControlStateValueOn, NSFont, NSFontAttributeName,
    NSForegroundColorAttributeName, NSImage, NSImageSymbolConfiguration, NSMenu, NSMenuDelegate, NSMenuItem, NSStatusBar, NSStatusItem, NSVariableStatusItemLength,
};
use objc2_foundation::{NSArray, NSAttributedString, NSDictionary, NSMutableAttributedString, NSString};
use serde_json::{Value, json};

use crate::mods::{self, Request};

/// The menu bar's own green, the same as the live dot in the tab bar.
const LIVE_GREEN: (f64, f64, f64) = (0x30 as f64 / 255.0, 0xd1 as f64 / 255.0, 0x58 as f64 / 255.0);
const SYMBOL: &str = "terminal";
const SYMBOL_LIVE: &str = "terminal.fill";

/// What the Perla agent last said about phones.
#[derive(Clone, Debug, Default, PartialEq)]
struct Phone {
    /// The agent answered `live` (it runs and this copy may ask it).
    reachable: bool,
    /// Who is watching the screen: name (or address) and since (unix seconds).
    viewer: Option<(String, f64)>,
    /// Each connected phone, by name (or address).
    phones: Vec<String>,
    /// Phone access, from `phone-settings`; None until it answered.
    allowed: Option<bool>,
}

static PHONE: Mutex<Option<Phone>> = Mutex::new(None);
static KICK: OnceLock<Mutex<mpsc::Sender<()>>> = OnceLock::new();
static CHANGED: OnceLock<async_channel::Sender<()>> = OnceLock::new();

#[derive(Clone, Debug, PartialEq)]
enum Action {
    Open,
    Focus(String),
    StopStream,
    SetAllowed(bool),
    Settings,
    Quit,
}

struct Ui {
    item: Retained<NSStatusItem>,
    menu: Retained<NSMenu>,
    target: Retained<Target>,
    /// What each item's tag does, rebuilt every time the menu opens.
    actions: Vec<Action>,
    /// The icon as last drawn: (agents needing you, streaming).
    shown: Option<(usize, bool)>,
    app: AsyncApp,
}

thread_local! {
    static UI: RefCell<Option<Ui>> = const { RefCell::new(None) };
}

define_class!(
    // SAFETY: NSObject has no subclassing requirements; the class has no ivars.
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "PerlaStatusMenuTarget"]
    struct Target;

    impl Target {
        #[unsafe(method(pick:))]
        fn pick(&self, sender: &NSMenuItem) {
            let tag = sender.tag();
            let action = UI.with_borrow(|ui| ui.as_ref().and_then(|ui| usize::try_from(tag).ok().and_then(|i| ui.actions.get(i).cloned())));
            if let Some(action) = action {
                perform(action);
            }
        }
    }

    unsafe impl NSObjectProtocol for Target {}

    unsafe impl NSMenuDelegate for Target {
        #[unsafe(method(menuNeedsUpdate:))]
        fn menu_needs_update(&self, _menu: &NSMenu) {
            rebuild_menu();
            kick();
        }
    }
);

impl Target {
    fn new(mtm: MainThreadMarker) -> Retained<Self> {
        let this = Self::alloc(mtm).set_ivars(());
        // SAFETY: NSObject's init on a freshly allocated instance.
        unsafe { msg_send![super(this), init] }
    }
}

/// Puts Perla in the menu bar. Call once, on the main thread, as the app starts.
pub fn install(cx: &mut App) {
    let Some(mtm) = MainThreadMarker::new() else { return };
    let item = NSStatusBar::systemStatusBar().statusItemWithLength(NSVariableStatusItemLength);
    item.setAutosaveName(Some(&NSString::from_str("Perla")));
    let target = Target::new(mtm);
    let menu = NSMenu::new(mtm);
    menu.setAutoenablesItems(false);
    menu.setDelegate(Some(ProtocolObject::from_ref(&*target)));
    item.setMenu(Some(&menu));
    if let Some(button) = item.button(mtm) {
        button.setImagePosition(NSCellImagePosition::ImageLeft);
    }
    UI.set(Some(Ui { item, menu, target, actions: Vec::new(), shown: None, app: cx.to_async() }));
    refresh_icon();

    let (changed_tx, changed_rx) = async_channel::bounded::<()>(1);
    let _ = CHANGED.set(changed_tx);
    // Redraws on the main thread whenever the agents or the phone change.
    cx.spawn(async move |_| {
        while changed_rx.recv().await.is_ok() {
            refresh_icon();
        }
    })
    .detach();

    let (kick_tx, kick_rx) = mpsc::channel();
    let _ = KICK.set(Mutex::new(kick_tx));
    if crate::perla::may_use_agent() {
        let _ = std::thread::Builder::new().name("perla-menubar".into()).spawn(move || poll(kick_rx));
    }
}

/// The window published new agents: the dot may change.
pub fn changed() {
    if let Some(tx) = CHANGED.get() {
        let _ = tx.try_send(());
    }
}

/// Ask the agent again now (the menu opened, or something was changed).
fn kick() {
    if let Some(tx) = KICK.get() {
        let _ = tx.lock().unwrap().send(());
    }
}

// ---- The phone's side, from the Perla agent.

fn agent_json(args: &[&str]) -> Option<Value> {
    let agent = crate::perla::agent()?;
    let mut command = crate::spawn::command(agent);
    command.args(args).stdin(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    let out = command.output().ok()?;
    if !out.status.success() {
        return None;
    }
    serde_json::from_slice(&out.stdout).ok()
}

/// `perladev-agent live` (who is connected and watching) into what the menu shows.
fn read_live(live: &Value) -> (Option<(String, f64)>, Vec<String>) {
    let label = |d: &Value| {
        d.get("name").and_then(Value::as_str).filter(|s| !s.is_empty()).or_else(|| d.get("address").and_then(Value::as_str)).map(str::to_owned)
    };
    let viewer = live.get("viewer").filter(|v| v.is_object()).map(|v| (label(v).unwrap_or_else(|| "a device".into()), v.get("since").and_then(Value::as_f64).unwrap_or(0.0)));
    let mut phones: Vec<String> = Vec::new();
    for d in live.get("phones").and_then(Value::as_array).into_iter().flatten() {
        if let Some(name) = label(d)
            && !phones.contains(&name)
        {
            phones.push(name);
        }
    }
    (viewer, phones)
}

/// Asks the agent every few seconds, and at once when kicked. `phone-settings`
/// asks Tailscale too, so it's read less often.
fn poll(kick: mpsc::Receiver<()>) {
    let mut settings_read: Option<Instant> = None;
    let mut allowed = None;
    loop {
        let live = agent_json(&["live"]);
        if settings_read.is_none_or(|t| t.elapsed() > Duration::from_secs(30)) {
            allowed = agent_json(&["phone-settings"]).and_then(|s| s.get("allowed").and_then(Value::as_bool)).or(allowed);
            settings_read = Some(Instant::now());
        }
        let (viewer, phones) = live.as_ref().map(read_live).unwrap_or_default();
        let next = Phone { reachable: live.is_some(), viewer, phones, allowed };
        let differs = {
            let mut slot = PHONE.lock().unwrap();
            let differs = slot.as_ref() != Some(&next);
            *slot = Some(next);
            differs
        };
        if differs {
            changed();
        }
        match kick.recv_timeout(Duration::from_secs(4)) {
            // A kick: read the settings again too, they may have just changed.
            Ok(()) => {
                while kick.try_recv().is_ok() {}
                settings_read = None;
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => return,
        }
    }
}

fn phone() -> Phone {
    PHONE.lock().unwrap().clone().unwrap_or_default()
}

// ---- The agents that need the person, from what the window published.

#[derive(Clone, Debug, PartialEq)]
struct Waiting {
    address: String,
    name: String,
    place: String,
    blocked: bool,
}

fn waiting(agents: &Value) -> Vec<Waiting> {
    let mut out: Vec<Waiting> = agents
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|a| {
            let status = a.get("status").and_then(Value::as_str)?;
            let blocked = match status {
                "blocked" => true,
                "done" => false,
                _ => return None,
            };
            let text = |k: &str| a.get(k).and_then(Value::as_str).filter(|s| !s.is_empty());
            let name = text("app").map(crate::programs::name).or_else(|| text("title").map(str::to_owned)).unwrap_or_else(|| "An agent".into());
            let place = match (text("space_name"), text("tab_name")) {
                (Some(s), Some(t)) => format!("{s} / {t}"),
                (Some(s), None) => s.to_owned(),
                (None, Some(t)) => t.to_owned(),
                (None, None) => String::new(),
            };
            Some(Waiting { address: text("address")?.to_owned(), name, place, blocked })
        })
        .collect();
    // Needing you first, each group in the window's order.
    out.sort_by_key(|w| !w.blocked);
    out
}

// ---- Drawing.

fn ns(s: &str) -> Retained<NSString> {
    NSString::from_str(s)
}

fn live_green() -> Retained<NSColor> {
    NSColor::colorWithSRGBRed_green_blue_alpha(LIVE_GREEN.0, LIVE_GREEN.1, LIVE_GREEN.2, 1.0)
}

fn symbol(name: &str, description: &str) -> Option<Retained<NSImage>> {
    let image = NSImage::imageWithSystemSymbolName_accessibilityDescription(&ns(name), Some(&ns(description)))?;
    image.setTemplate(true);
    Some(image)
}

/// A symbol drawn in the live green. The menu bar draws template images in its
/// own color whatever the button's tint, so this one isn't a template.
fn green_symbol(name: &str, description: &str) -> Option<Retained<NSImage>> {
    let image = symbol(name, description)?;
    let green = NSImageSymbolConfiguration::configurationWithPaletteColors(&NSArray::from_retained_slice(&[live_green()]));
    let image = image.imageWithSymbolConfiguration(&green)?;
    image.setTemplate(false);
    Some(image)
}

fn refresh_icon() {
    let Some(mtm) = MainThreadMarker::new() else { return };
    let needs = waiting(&mods::agents()).iter().filter(|w| w.blocked).count();
    let streaming = phone().viewer.is_some();
    UI.with_borrow_mut(|ui| {
        let Some(ui) = ui.as_mut() else { return };
        if ui.shown == Some((needs, streaming)) {
            return;
        }
        ui.shown = Some((needs, streaming));
        let Some(button) = ui.item.button(mtm) else { return };
        let description = match (needs, streaming) {
            (0, false) => "Perla".to_owned(),
            (0, true) => "Perla, streaming to a phone".to_owned(),
            (1, s) => format!("Perla, an agent needs you{}", if s { ", streaming to a phone" } else { "" }),
            (n, s) => format!("Perla, {n} agents need you{}", if s { ", streaming to a phone" } else { "" }),
        };
        let image = if streaming { green_symbol(SYMBOL_LIVE, &description) } else { symbol(SYMBOL, &description) };
        button.setImage(image.as_deref());
        if needs > 0 {
            button.setAttributedTitle(&dot());
        } else {
            button.setTitle(&ns(""));
        }
        button.setToolTip(Some(&ns(&description)));
    });
}

/// "● Streaming to …", the dot in the live green like the tab bar's.
fn live_title(text: &str) -> Retained<NSAttributedString> {
    let dot = NSMutableAttributedString::from_attributed_nsstring(&colored("\u{25CF}  ", &live_green(), 13.0));
    dot.appendAttributedString(&colored(text, &NSColor::labelColor(), 13.0));
    Retained::into_super(dot)
}

fn colored(text: &str, color: &NSColor, size: f64) -> Retained<NSAttributedString> {
    let color: Retained<AnyObject> = Retained::into_super(Retained::into_super(color.retain()));
    let font: Retained<AnyObject> = Retained::into_super(Retained::into_super(NSFont::menuFontOfSize(size)));
    // SAFETY: the keys are AppKit's own attribute names, with a color and a font.
    let (color_key, font_key) = unsafe { (NSForegroundColorAttributeName, NSFontAttributeName) };
    let attributes = NSDictionary::<NSString, AnyObject>::from_retained_objects(&[color_key, font_key], &[color, font]);
    // SAFETY: a plain string with color and font attributes.
    unsafe { NSAttributedString::initWithString_attributes(NSAttributedString::alloc(), &ns(text), Some(&attributes)) }
}

/// The dot beside the icon while an agent needs the person.
fn dot() -> Retained<NSAttributedString> {
    colored("\u{25CF}", &NSColor::systemRedColor(), 9.0)
}

fn rebuild_menu() {
    let Some(mtm) = MainThreadMarker::new() else { return };
    let agents = waiting(&mods::agents());
    let phone = phone();
    let use_agent = crate::perla::may_use_agent();
    UI.with_borrow_mut(|ui| {
        let Some(ui) = ui.as_mut() else { return };
        ui.menu.removeAllItems();
        ui.actions.clear();
        let target: &AnyObject = &ui.target;
        let menu = &ui.menu;
        let actions = &mut ui.actions;
        let mut add = |title: &str, action: Option<Action>, key: &str| -> Retained<NSMenuItem> {
            let selector = action.is_some().then_some(sel!(pick:));
            // SAFETY: `pick:` is Target's, and Target outlives the menu (both in UI).
            let item = unsafe { NSMenuItem::initWithTitle_action_keyEquivalent(NSMenuItem::alloc(mtm), &ns(title), selector, &ns(key)) };
            match action {
                Some(action) => {
                    // SAFETY: as above.
                    unsafe { item.setTarget(Some(target)) };
                    item.setTag(actions.len() as isize);
                    actions.push(action);
                }
                None => item.setEnabled(false),
            }
            menu.addItem(&item);
            item
        };
        let header = |title: &str| {
            let item = NSMenuItem::sectionHeaderWithTitle(&ns(title), mtm);
            menu.addItem(&item);
        };

        add("Open Perla", Some(Action::Open), "");
        menu.addItem(&NSMenuItem::separatorItem(mtm));

        let (blocked, done): (Vec<_>, Vec<_>) = agents.into_iter().partition(|w| w.blocked);
        if blocked.is_empty() && done.is_empty() {
            add("No agents need you", None, "");
        }
        for (title, group) in [("Needs You", blocked), ("Done", done)] {
            if group.is_empty() {
                continue;
            }
            header(title);
            for w in group {
                let item = add(&w.name, Some(Action::Focus(w.address.clone())), "");
                if !w.place.is_empty() {
                    item.setSubtitle(Some(&ns(&w.place)));
                }
            }
        }

        menu.addItem(&NSMenuItem::separatorItem(mtm));
        header("Phone");
        if !use_agent || !phone.reachable {
            add(if use_agent { "Phone connection isn't running" } else { "Phone connection is off in this copy" }, None, "");
        } else {
            if let Some((name, since)) = &phone.viewer {
                let item = add(&format!("Live: streaming to {name}"), None, "");
                item.setAttributedTitle(Some(&live_title(&format!("Streaming to {name}"))));
                if let Some(minutes) = minutes_since(*since) {
                    item.setSubtitle(Some(&ns(&minutes)));
                }
                add("Stop Stream", Some(Action::StopStream), "");
            }
            if phone.phones.is_empty() {
                add("No phone connected", None, "");
            }
            for name in &phone.phones {
                let item = add(name, None, "");
                item.setSubtitle(Some(&ns("Connected")));
            }
            if let Some(allowed) = phone.allowed {
                let item = add("Allow Phones to Connect", Some(Action::SetAllowed(!allowed)), "");
                item.setState(if allowed { NSControlStateValueOn } else { NSControlStateValueOff });
            }
        }

        menu.addItem(&NSMenuItem::separatorItem(mtm));
        add("Settings\u{2026}", Some(Action::Settings), ",");
        menu.addItem(&NSMenuItem::separatorItem(mtm));
        add("Quit Perla", Some(Action::Quit), "q");
    });
}

fn minutes_since(since: f64) -> Option<String> {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).ok()?.as_secs_f64();
    if since <= 0.0 {
        return None;
    }
    let minutes = ((now - since).max(0.0) / 60.0).floor() as u64;
    Some(match minutes {
        0 => "Just started".into(),
        m if m < 60 => format!("For {m} min"),
        m => format!("For {} h {:02} min", m / 60, m % 60),
    })
}

// ---- Doing.

fn with_app(f: impl FnOnce(&mut App) + 'static) {
    let app = UI.with_borrow(|ui| ui.as_ref().map(|ui| ui.app.clone()));
    // Later, from the run loop: AppKit called us, not GPUI, so nothing is borrowed then.
    if let Some(app) = app {
        app.spawn(async move |cx: &mut AsyncApp| cx.update(f)).detach();
    }
}

/// The window to the front, even from hidden (the red button hides the app on macOS).
fn open() {
    if let Some(mtm) = MainThreadMarker::new() {
        NSApplication::sharedApplication(mtm).unhide(None);
    }
    with_app(|cx| {
        cx.activate(true);
        let (reply, _) = mpsc::channel();
        mods::request(Request::Control { cmd: json!({ "raise": true }), reply });
    });
}

fn agent_change(args: &'static [&'static str]) {
    std::thread::spawn(move || {
        let _ = agent_json(args);
        kick();
    });
}

fn perform(action: Action) {
    match action {
        Action::Open => open(),
        Action::Focus(terminal) => {
            open();
            mods::request(Request::Run { name: "agent.focus".into(), args: json!({ "terminal": terminal }) });
        }
        Action::StopStream => agent_change(&["stop-stream"]),
        Action::SetAllowed(true) => agent_change(&["set-allowed", "on"]),
        Action::SetAllowed(false) => agent_change(&["set-allowed", "off"]),
        Action::Settings => {
            open();
            mods::request(Request::Run { name: "app.settings".into(), args: Value::Null });
        }
        Action::Quit => with_app(|cx| cx.quit()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agents_needing_you_come_first_and_others_stay_out() {
        let agents = json!([
            { "address": "t1", "status": "done", "app": "", "title": "build", "space_name": "api", "tab_name": "1" },
            { "address": "t2", "status": "working", "title": "busy" },
            { "address": "t3", "status": "blocked", "title": "asks", "space_name": "web" },
            { "address": "t4", "status": "idle" },
            { "status": "blocked", "title": "no address" },
        ]);
        let w = waiting(&agents);
        assert_eq!(w.iter().map(|w| w.address.as_str()).collect::<Vec<_>>(), ["t3", "t1"]);
        assert!(w[0].blocked && !w[1].blocked);
        assert_eq!((w[0].name.as_str(), w[0].place.as_str()), ("asks", "web"));
        assert_eq!((w[1].name.as_str(), w[1].place.as_str()), ("build", "api / 1"));
    }

    #[test]
    fn live_shows_the_viewer_and_each_phone_once() {
        let live = json!({
            "phones": [{ "name": "Sam's iPhone", "address": "100.1" }, { "name": "", "address": "100.2" }, { "name": "Sam's iPhone", "address": "100.1" }],
            "viewer": { "name": "", "address": "100.2", "since": 1700000000.0 },
        });
        let (viewer, phones) = read_live(&live);
        assert_eq!(viewer, Some(("100.2".into(), 1700000000.0)));
        assert_eq!(phones, ["Sam's iPhone", "100.2"]);
        assert_eq!(read_live(&json!({ "phones": [], "viewer": null })), (None, vec![]));
    }
}
