//! Perla: what lets a paired iPhone or iPad reach this Mac.
//!
//! The Perla agent (`perladev-agent`) is its own program. It serves the phone
//! over Tailscale: this Mac's screen, files and apps, and a relay to
//! herdr-core for terminals. The app starts it and leaves it running, like
//! the core, so closing the window doesn't cut the phone off.

use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::time::Duration;

const DEFAULT_PORT: u16 = 7878;

fn home() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".perladev")
}

/// Where the agent is, in order: `PERLA_AGENT`; inside the app bundle; beside
/// this program; then `~/.perladev/bin`, where a build from source puts it.
pub fn agent() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok();
    let dir = exe.as_deref().and_then(|e| e.parent());
    let candidates = [
        std::env::var_os("PERLA_AGENT").map(PathBuf::from),
        dir.map(|d| d.join("../Helpers/perladev-agent")),
        dir.map(|d| d.join("perladev-agent")),
        Some(home().join("bin/perladev-agent")),
    ];
    candidates.into_iter().flatten().find(|p| p.is_file())
}

/// The port in the agent's own config, which it writes on its first start.
fn port() -> u16 {
    std::fs::read_to_string(home().join("config.json"))
        .ok()
        .and_then(|text| serde_json::from_str::<serde_json::Value>(&text).ok())
        .and_then(|config| config["port"].as_u64())
        .and_then(|port| u16::try_from(port).ok())
        .unwrap_or(DEFAULT_PORT)
}

/// An agent already on its port, such as one started by hand, stays in charge.
fn running(port: u16) -> bool {
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    TcpStream::connect_timeout(&address, Duration::from_millis(300)).is_ok()
}

/// Whether this start may launch the agent. A scratch home (tests, experiments)
/// only does when it names an agent itself, so it never starts the person's.
fn wanted() -> bool {
    std::env::var_os("HERDR_APP_HOME").is_none() || std::env::var_os("PERLA_AGENT").is_some()
}

/// Whether this copy may talk to the agent at all (the menu bar asks it too).
pub fn may_use_agent() -> bool {
    wanted()
}

/// Puts the agent's folder on PATH, so the `mac` mod and terminals can run
/// `perladev-agent`. Call before other threads start.
pub fn fill_path() {
    let Some(dir) = agent().and_then(|a| a.canonicalize().ok()).and_then(|a| a.parent().map(PathBuf::from)) else { return };
    let path = std::env::var_os("PATH").unwrap_or_default();
    let mut dirs: Vec<PathBuf> = std::env::split_paths(&path).filter(|d| *d != dir).collect();
    dirs.push(dir);
    if let Ok(joined) = std::env::join_paths(dirs) {
        // SAFETY: set once at start, before other threads read the environment.
        unsafe { std::env::set_var("PATH", joined) };
    }
}

/// Keeps the agent running while the app is open: starts it now, and again if it ever stops.
pub fn start_agent() {
    if !wanted() {
        return;
    }
    start_if_needed();
    let _ = std::thread::Builder::new().name("perla-agent-watch".into()).spawn(|| {
        loop {
            std::thread::sleep(Duration::from_secs(10));
            start_if_needed();
        }
    });
}

/// Starts the agent unless one is running. Never stops or replaces one.
fn start_if_needed() {
    let Some(agent) = agent() else {
        tracing::info!("no Perla agent found: phones can't connect until it is installed");
        return;
    };
    if running(port()) {
        return;
    }
    let dir = home();
    let _ = std::fs::create_dir_all(&dir);
    let log = std::fs::OpenOptions::new().create(true).append(true).open(dir.join("agent.log"));
    let mut command = crate::spawn::command(&agent);
    command.arg("serve").stdin(std::process::Stdio::null());
    if let Some(home) = std::env::var_os("HOME") {
        command.current_dir(home);
    }
    match log.and_then(|out| Ok((out.try_clone()?, out))) {
        Ok((out, err)) => {
            command.stdout(out).stderr(err);
        }
        Err(_) => {
            command.stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
        }
    }
    // Its own process group: quitting the app must not take the agent with it.
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
    }
    match command.spawn() {
        Ok(mut child) => {
            tracing::info!("started the Perla agent at {}", agent.display());
            // Waited on, so an agent that quits (`perladev-agent quit`, a crash) doesn't stay a zombie.
            let _ = std::thread::Builder::new().name("perla-agent-wait".into()).spawn(move || {
                let _ = child.wait();
            });
        }
        Err(e) => tracing::warn!("the Perla agent did not start: {e}"),
    }
}

/// `perla.unpair_all`: every phone must pair again. The agent does it; the
/// Settings page shows the result the next time it reads the agent.
pub fn unpair_all() -> Result<(), String> {
    let agent = agent().ok_or("The Perla agent isn't installed.")?;
    let mut command = crate::spawn::command(agent);
    command.arg("unpair-all");
    run_quietly(command);
    Ok(())
}

/// Where the person chose to be told, given whether the window is in front.
/// Returns (the paired phone, this Mac).
fn notify_targets(settings: &crate::settings::Settings, window_active: bool) -> (bool, bool) {
    (settings.notify_phone, settings.notify_mac && !window_active)
}

/// Tells the person outside the window that an agent needs them or finished:
/// the paired phone and this Mac's Notification Center, each as Settings says
/// (`notify_phone`, `notify_mac`). Neither waits, and neither failing matters
/// to the app.
pub fn notify(title: &str, place: Option<&str>, window_active: bool) {
    if !wanted() {
        return;
    }
    let (to_phone, on_this_mac) = notify_targets(&crate::settings::get(), window_active);
    let body = place.unwrap_or("Perla");
    if to_phone && let Some(agent) = agent() {
        let mut command = crate::spawn::command(agent);
        command.args(["notify", "--title", title, body]);
        run_quietly(command);
    }
    #[cfg(target_os = "macos")]
    if on_this_mac {
        // The text travels as arguments, so nothing in it is read as a script.
        let mut command = crate::spawn::command("/usr/bin/osascript");
        command.args(["-e", "on run argv", "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, body]);
        run_quietly(command);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = on_this_mac;
}

// ---- Start at login.
//
// The app registers itself with SMAppService (macOS 13 and later): it shows
// in System Settings > General > Login Items as Perla, with its icon, the
// person can turn it off there too, and it follows the bundle. Earlier builds
// wrote a per-user LaunchAgent that runs `open <bundle>`; that file is now only
// read once, to carry its choice over, and is still what macOS 12 gets.

const LOGIN_LABEL: &str = "com.example.perla";

/// This program's app bundle, when it is an installed app: not a build from
/// source, a translocated copy or one still on a disk image.
fn installed_bundle(exe: &Path) -> Option<PathBuf> {
    if !cfg!(target_os = "macos") || exe.starts_with("/Volumes") || exe.components().any(|c| c.as_os_str() == "AppTranslocation" || c.as_os_str() == "target") {
        return None;
    }
    // Perla.app/Contents/MacOS/PerlaDev
    let bundle = exe.parent()?.parent()?.parent()?;
    (bundle.extension()? == "app").then(|| bundle.to_path_buf())
}

fn this_bundle() -> Option<PathBuf> {
    installed_bundle(&std::env::current_exe().ok()?.canonicalize().ok()?)
}

fn login_agent_path() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/LaunchAgents").join(format!("{LOGIN_LABEL}.plist"))
}

/// Login items are the person's: a scratch home (tests, experiments) never changes them.
fn may_change_login_items() -> bool {
    std::env::var_os("HERDR_APP_HOME").is_none()
}

/// What `perla()` tells mods: the installed bundle (null for a build from
/// source), whether it starts at login, and whether macOS still waits for
/// the person to allow that in System Settings.
pub fn app_info() -> serde_json::Value {
    let bundle = this_bundle();
    let (on, approval) = match bundle.as_ref().and_then(|_| login::status()) {
        Some(login::Status::Enabled) => (true, false),
        Some(login::Status::RequiresApproval) => (true, true),
        Some(login::Status::Off) => (false, false),
        None => (login_agent_path().is_file(), false),
    };
    serde_json::json!({
        "bundle": bundle.map(|b| b.to_string_lossy().into_owned()),
        "start_at_login": on,
        "login_needs_approval": approval,
    })
}

/// `perla.start_at_login`: registers the app as a login item, or removes it.
/// Nothing opens now; macOS opens the app at the next login.
pub fn set_start_at_login(on: bool) -> Result<(), String> {
    let path = login_agent_path();
    let remove_legacy = || match std::fs::remove_file(&path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(format!("couldn't remove {}: {e}", path.display())),
        _ => Ok(()),
    };
    if !may_change_login_items() {
        return Err("This copy of Perla runs on a scratch home, so it leaves login items alone.".into());
    }
    if login::available() {
        if on {
            this_bundle().ok_or("Starting at login needs the installed app, not a build from source.")?;
        }
        login::set(on)?;
        return remove_legacy();
    }
    if !on {
        return remove_legacy();
    }
    let bundle = this_bundle().ok_or("Starting at login needs the installed app, not a build from source.")?;
    write_login_agent(&path, &bundle)
}

/// What to do with a LaunchAgent an earlier build left, as the app starts.
#[derive(Debug, PartialEq)]
enum Carry {
    /// None there, or not ours: starting at login stays as it is (off stays off).
    Nothing,
    /// It was on: register with SMAppService, then remove the file.
    Register,
    /// It was on, for another bundle (Perla Dev.app), and SMAppService isn't here: point it at this one.
    Rewrite,
}

fn carry(plist: Option<&str>, bundle: &Path, modern: bool) -> Carry {
    let Some(text) = plist.filter(|t| t.contains(&format!("<string>{LOGIN_LABEL}</string>"))) else { return Carry::Nothing };
    if modern {
        Carry::Register
    } else if text.contains(&format!("<string>{}</string>", escape(&bundle.to_string_lossy()))) {
        Carry::Nothing
    } else {
        Carry::Rewrite
    }
}

/// Carries an earlier build's choice to start at login over to this app
/// (`Perla Dev.app` became `Perla.app`). Only from the installed app, and
/// only when it was on: an absent file leaves it off.
pub fn carry_login_item() {
    if !may_change_login_items() {
        return;
    }
    let Some(bundle) = this_bundle() else { return };
    let path = login_agent_path();
    let text = std::fs::read_to_string(&path).ok();
    let outcome = match carry(text.as_deref(), &bundle, login::available()) {
        Carry::Nothing => return,
        Carry::Register => login::set(true).and_then(|()| std::fs::remove_file(&path).map_err(|e| e.to_string())),
        Carry::Rewrite => write_login_agent(&path, &bundle),
    };
    match outcome {
        Ok(()) => tracing::info!("start at login now opens {}", bundle.display()),
        Err(e) => tracing::warn!("couldn't carry start at login over to {}: {e}", bundle.display()),
    }
}

fn write_login_agent(path: &Path, bundle: &Path) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("couldn't create {}: {e}", dir.display()))?;
    }
    crate::persist::write_atomic(path, login_plist(bundle)).map_err(|e| format!("couldn't write {}: {e}", path.display()))
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

fn login_plist(bundle: &Path) -> String {
    let bundle = escape(&bundle.to_string_lossy());
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>{LOGIN_LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>{bundle}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
"#
    )
}

/// SMAppService's main app service: this bundle as a login item.
#[cfg(target_os = "macos")]
mod login {
    use objc2::msg_send;
    use objc2::rc::Retained;
    use objc2::runtime::{AnyClass, AnyObject};
    use objc2_foundation::NSError;

    #[link(name = "ServiceManagement", kind = "framework")]
    unsafe extern "C" {}

    #[derive(Debug, PartialEq)]
    pub enum Status {
        Off,
        Enabled,
        RequiresApproval,
    }

    fn service() -> Option<Retained<AnyObject>> {
        let class = AnyClass::get(c"SMAppService")?;
        // SAFETY: +[SMAppService mainAppService] (macOS 13) takes nothing and returns an object.
        unsafe { msg_send![class, mainAppService] }
    }

    pub fn available() -> bool {
        AnyClass::get(c"SMAppService").is_some()
    }

    /// None where SMAppService isn't (macOS 12).
    pub fn status() -> Option<Status> {
        let service = service()?;
        // SAFETY: -[SMAppService status] returns SMAppServiceStatus, an NSInteger.
        let status: isize = unsafe { msg_send![&*service, status] };
        Some(match status {
            1 => Status::Enabled,
            2 => Status::RequiresApproval,
            _ => Status::Off,
        })
    }

    pub fn set(on: bool) -> Result<(), String> {
        let service = service().ok_or("Login items need macOS 13 or later.")?;
        let already = status() == Some(if on { Status::Enabled } else { Status::Off });
        if already {
            return Ok(());
        }
        // SAFETY: register/unregisterAndReturnError: take an NSError out-pointer and return BOOL.
        let result: Result<(), Retained<NSError>> =
            unsafe { if on { msg_send![&*service, registerAndReturnError: _] } else { msg_send![&*service, unregisterAndReturnError: _] } };
        result.map_err(|e| e.localizedDescription().to_string())
    }
}

#[cfg(not(target_os = "macos"))]
mod login {
    #[derive(Debug, PartialEq)]
    pub enum Status {
        Off,
        Enabled,
        RequiresApproval,
    }
    pub fn available() -> bool {
        false
    }
    pub fn status() -> Option<Status> {
        None
    }
    pub fn set(_on: bool) -> Result<(), String> {
        Err("Login items are macOS only.".into())
    }
}

/// Runs a short helper off the UI thread and collects it when it ends.
fn run_quietly(mut command: std::process::Command) {
    command.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    std::thread::spawn(move || {
        let _ = command.status();
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_listening_is_not_running() {
        // Port 1 needs root to bind, so nothing of ours is there.
        assert!(!running(1));
    }

    #[test]
    fn a_listener_counts_as_running() {
        let listener = std::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        assert!(running(listener.local_addr().unwrap().port()));
    }

    #[test]
    fn notifications_go_where_settings_say() {
        use crate::settings::Settings;
        let on = Settings::default();
        assert_eq!(notify_targets(&on, false), (true, true), "both, in the background");
        assert_eq!(notify_targets(&on, true), (true, false), "this Mac only when the window is in the background");
        let off = Settings { notify_phone: false, notify_mac: false, ..Settings::default() };
        assert_eq!(notify_targets(&off, false), (false, false));
        let no_phone = Settings { notify_phone: false, ..Settings::default() };
        assert_eq!(notify_targets(&no_phone, false), (false, true));
    }

    #[test]
    fn start_at_login_is_only_offered_from_an_installed_bundle() {
        #[cfg(target_os = "macos")]
        {
            let bundle = PathBuf::from("/Users/a/Applications/Perla.app");
            assert_eq!(installed_bundle(&bundle.join("Contents/MacOS/PerlaDev")), Some(bundle));
            assert_eq!(installed_bundle(Path::new("/Volumes/Perla/Perla.app/Contents/MacOS/PerlaDev")), None);
            assert_eq!(installed_bundle(Path::new("/private/var/folders/AppTranslocation/x/d/Perla.app/Contents/MacOS/PerlaDev")), None);
        }
        assert_eq!(installed_bundle(Path::new("/Users/a/Herdr-App/target/debug/herdr-app")), None);
    }

    #[test]
    fn login_agent_is_written_with_the_bundle_it_opens() {
        let dir = std::env::temp_dir().join(format!("perla-login-{}", std::process::id()));
        let path = dir.join("Library/LaunchAgents/test.plist");
        write_login_agent(&path, Path::new("/Users/a/Applications/R&D <Perla> Dev.app")).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains(&format!("<string>{LOGIN_LABEL}</string>")), "{text}");
        assert!(text.contains("<string>/usr/bin/open</string>"), "{text}");
        assert!(text.contains("<string>/Users/a/Applications/R&amp;D &lt;Perla&gt; Dev.app</string>"), "{text}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_earlier_login_agent_carries_over_only_when_it_was_on() {
        let old = login_plist(Path::new("/Users/a/Applications/Perla Dev.app"));
        let new_bundle = Path::new("/Users/a/Applications/Perla.app");
        // Off (no file) stays off, on either system.
        assert_eq!(carry(None, new_bundle, true), Carry::Nothing);
        assert_eq!(carry(None, new_bundle, false), Carry::Nothing);
        // Someone else's file under our name is left alone.
        assert_eq!(carry(Some("<plist><string>com.example.other</string></plist>"), new_bundle, true), Carry::Nothing);
        // On: SMAppService takes over, or the file follows the new bundle.
        assert_eq!(carry(Some(&old), new_bundle, true), Carry::Register);
        assert_eq!(carry(Some(&old), new_bundle, false), Carry::Rewrite);
        // Already pointing here: nothing to do.
        assert_eq!(carry(Some(&login_plist(new_bundle)), new_bundle, false), Carry::Nothing);
    }

    #[test]
    fn rewriting_the_login_agent_points_it_at_the_new_bundle() {
        let dir = std::env::temp_dir().join(format!("perla-carry-{}", std::process::id()));
        let path = dir.join("Library/LaunchAgents/test.plist");
        write_login_agent(&path, Path::new("/Users/a/Applications/Perla Dev.app")).unwrap();
        write_login_agent(&path, Path::new("/Users/a/Applications/Perla.app")).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.contains("<string>/Users/a/Applications/Perla.app</string>") && !text.contains("Perla Dev.app"), "{text}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
