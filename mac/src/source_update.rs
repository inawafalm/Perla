//! Updates for a Perla built from its own repository with `./install.sh`. That script builds
//! the app with `PERLA_SOURCE` (the clone) and `PERLA_BUILT` (the commit it was built from), so
//! the app can look for new commits there: a little after it opens, then every few hours.
//! `./install.sh status` does the looking (git fetch, what changed, whether the copy has changes
//! of its own); the frame shows what's waiting and offers to update in a terminal tab.
//!
//! An app built any other way has no `PERLA_SOURCE`, and this stays off.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::Duration;

const FIRST: Duration = Duration::from_secs(90);
const EVERY: Duration = Duration::from_secs(4 * 60 * 60);

/// The clone this app was built from, when it was built by `./install.sh`.
pub fn source() -> Option<&'static str> {
    option_env!("PERLA_SOURCE").filter(|s| !s.is_empty())
}

fn built() -> &'static str {
    option_env!("PERLA_BUILT").unwrap_or("")
}

/// An update waiting in the repository.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Waiting {
    /// The commit it brings the copy to: what a dismissal remembers.
    pub upstream: String,
    pub behind: u32,
    /// For the Mac app (and the agent inside it the phone talks to).
    pub mac: bool,
    /// For the iPhone and iPad app.
    pub phone: bool,
    /// The copy has changes of its own: an agent brings the update in, keeping them.
    pub mine: bool,
    /// `claude` or `codex`, whichever is installed (Claude Code first).
    pub agent: Option<String>,
    /// The newest changes' titles.
    pub changes: Vec<String>,
}

impl Waiting {
    /// "the Mac and iPhone & iPad apps", for the pill.
    pub fn parts(&self) -> &'static str {
        match (self.mac, self.phone) {
            (true, true) => "the Mac and iPhone apps",
            (true, false) => "the Mac app",
            _ => "the iPhone and iPad app",
        }
    }

    /// The `./install.sh` parts to rebuild.
    pub fn install_args(&self) -> &'static str {
        match (self.mac, self.phone) {
            (true, true) => "mac phone",
            (true, false) => "mac",
            _ => "phone",
        }
    }
}

/// What `./install.sh status` printed. Nothing to show when only the docs changed.
pub fn parse(out: &str) -> Option<Waiting> {
    let mut w = Waiting::default();
    for line in out.lines() {
        let Some((key, value)) = line.split_once('=') else { continue };
        match key {
            "upstream" => w.upstream = value.to_owned(),
            "behind" => w.behind = value.trim().parse().unwrap_or(0),
            "mac" => w.mac = value == "1",
            "phone" => w.phone = value == "1",
            "mine" => w.mine = value == "1",
            "agent" => w.agent = Some(value.to_owned()).filter(|a| a == "claude" || a == "codex"),
            "change" => w.changes.push(value.to_owned()),
            _ => {}
        }
    }
    (w.behind > 0 && (w.mac || w.phone) && !w.upstream.is_empty()).then_some(w)
}

static WAITING: Mutex<Option<Waiting>> = Mutex::new(None);
static POKED: AtomicBool = AtomicBool::new(false);
static WAKE: (Mutex<()>, Condvar) = (Mutex::new(()), Condvar::new());

pub fn waiting() -> Option<Waiting> {
    WAITING.lock().unwrap().clone()
}

/// Look again now (after an update ran, or when asked).
pub fn check_now() {
    POKED.store(true, Ordering::SeqCst);
    WAKE.1.notify_all();
}

fn sleep(d: Duration) {
    let guard = WAKE.0.lock().unwrap();
    let _ = WAKE.1.wait_timeout_while(guard, d, |_| !POKED.swap(false, Ordering::SeqCst));
}

pub fn start() {
    let Some(source) = source() else { return };
    std::thread::Builder::new()
        .name("source-update".into())
        .spawn(move || {
            sleep(FIRST);
            loop {
                match check(source) {
                    Ok(found) => *WAITING.lock().unwrap() = found,
                    Err(e) => tracing::info!("couldn't look for Perla updates: {e}"),
                }
                sleep(EVERY);
            }
        })
        .ok();
}

fn check(source: &str) -> Result<Option<Waiting>, String> {
    // A login shell, for the PATH that finds git, claude and codex as a terminal would.
    let out = crate::spawn::command("/bin/zsh")
        .args(["-lc", "./install.sh status --built \"$1\"", "perla", built()])
        .current_dir(source)
        .env("GIT_TERMINAL_PROMPT", "0")
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&out.stdout);
    if !out.status.success() {
        return Err(text.lines().find_map(|l| l.strip_prefix("error=")).unwrap_or("install.sh status failed").to_owned());
    }
    Ok(parse(&text))
}

/// The terminal tab that updates: `./install.sh update`, or the person's agent when the copy has
/// changes of its own. The tab's shell stays open after, to read what happened.
pub fn tab_argv(w: &Waiting, how: &str) -> Vec<String> {
    let after = "; exec \"${SHELL:-/bin/zsh}\" -l";
    let (script, arg) = match how {
        "claude" | "codex" => (format!("{how} \"$1\"{after}"), agent_prompt(w)),
        _ => (format!("./install.sh update --built \"$1\"{after}"), built().to_owned()),
    };
    vec!["/bin/zsh".into(), "-lc".into(), script, "perla-update".into(), arg]
}

fn agent_prompt(w: &Waiting) -> String {
    let changes = w.changes.iter().map(|c| format!("- {c}")).collect::<Vec<_>>().join("\n");
    format!(
        "Perla, this repository, has an update on origin/main ({behind} new commit{s}):\n{changes}\n\n\
         I've changed some of Perla myself. Bring the update in and keep my changes:\n\
         1. Look at what I changed (git status, and git log origin/main..HEAD). Commit any uncommitted work of mine first.\n\
         2. git fetch, then merge origin/main. Don't rebase, reset or discard anything of mine.\n\
         3. Resolve conflicts so both my changes and the update work. Commits marked \"Perla-Identity\" hold my bundle id \
         and Apple team: keep those values.\n\
         4. Build and install: ./install.sh {parts} (it puts my identity into any new files).\n\
         5. Tell me what the update changed, and how my changes fit in with it.",
        behind = w.behind,
        s = if w.behind == 1 { "" } else { "s" },
        parts = w.install_args(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_install_sh_prints() {
        let w = parse("upstream=abc\nbehind=3\nmac=1\nphone=0\nmine=1\nagent=claude\nchange=One\nchange=Two\n").unwrap();
        assert_eq!((w.behind, w.mac, w.phone, w.mine), (3, true, false, true));
        assert_eq!(w.agent.as_deref(), Some("claude"));
        assert_eq!(w.changes, ["One", "Two"]);
        assert_eq!(w.parts(), "the Mac app");
        assert_eq!(w.install_args(), "mac");
    }

    #[test]
    fn nothing_to_show_when_up_to_date_or_only_docs_changed() {
        assert_eq!(parse("upstream=abc\nbehind=0\nmac=0\nphone=0\nmine=0\nagent=\n"), None);
        assert_eq!(parse("upstream=abc\nbehind=2\nmac=0\nphone=0\nmine=0\nagent=\n"), None);
        assert_eq!(parse("error=can't reach the repository"), None);
    }

    #[test]
    fn an_agent_gets_the_update_and_keeps_your_changes() {
        let w = parse("upstream=abc\nbehind=1\nmac=1\nphone=1\nmine=1\nagent=codex\nchange=New tabs\n").unwrap();
        let argv = tab_argv(&w, "codex");
        assert_eq!(argv[..2], ["/bin/zsh", "-lc"]);
        assert!(argv[2].starts_with("codex \"$1\""));
        assert!(argv[4].contains("1 new commit):\n- New tabs"));
        assert!(argv[4].contains("./install.sh mac phone"));
        let argv = tab_argv(&w, "install");
        assert!(argv[2].starts_with("./install.sh update --built"));
    }
}
