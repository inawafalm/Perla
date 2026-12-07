//! The core as a login job of Perla's, so it never runs as this app's child.
//!
//! `hc` starts its core through a one-shot launchd job, so quitting the app that asked for it
//! doesn't end the terminals. Right after login that job can miss `hc`'s 10 s handshake, and `hc`
//! then starts the core as a direct child of whoever asked: this app, which may take every terminal
//! with it when it quits (seen 2026-12-03: "launchd startup failed; starting directly").
//!
//! So a LaunchAgent of Perla's runs `hc server start` at login and once a minute after, which
//! starts the core when it isn't running and does nothing when it is. The app waits for that core
//! before connecting, instead of starting one itself. Should `hc` still fall back to a direct
//! start under the job, the core is the job's child, not the app's, and the job leaves it running.

use std::{
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

pub const LABEL: &str = "com.example.perla.core";
/// So Login Items in System Settings lists it under Perla.
const BUNDLE_ID: &str = "com.example.perla.mac";
/// How often the job makes sure the core is up.
const INTERVAL_SECS: u32 = 60;
/// Longest the app waits for the job's core: `hc`'s handshake, then a direct start.
const WAIT: Duration = Duration::from_secs(25);

/// What the job runs and where its plist goes.
pub struct Job {
    pub label: String,
    pub plist: PathBuf,
    pub hc: PathBuf,
    /// The core's environment: the app's PATH, which reaches the person's tools.
    pub path_env: String,
    /// A private session, for tests. The person's own core is the default one.
    pub session: Option<String>,
}

impl Job {
    /// The person's job, for the core at `hc`.
    pub fn for_core(hc: &Path) -> Job {
        Job {
            label: LABEL.into(),
            plist: home().join("Library/LaunchAgents").join(format!("{LABEL}.plist")),
            hc: hc.into(),
            path_env: std::env::var("PATH").unwrap_or_default(),
            session: None,
        }
    }

    pub fn plist_text(&self) -> String {
        let mut env = format!("        <key>PATH</key>\n        <string>{}</string>\n", escape(&self.path_env));
        if let Some(session) = &self.session {
            env += &format!("        <key>HC_SESSION</key>\n        <string>{}</string>\n", escape(session));
        }
        format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>{label}</string>
    <key>ProgramArguments</key>
    <array>
        <string>{hc}</string>
        <string>server</string>
        <string>start</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
{env}    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>StartInterval</key>
    <integer>{INTERVAL_SECS}</integer>
    <key>AbandonProcessGroup</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardInPath</key>
    <string>/dev/null</string>
    <key>StandardOutPath</key>
    <string>/dev/null</string>
    <key>StandardErrorPath</key>
    <string>/dev/null</string>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>{BUNDLE_ID}</string>
    </array>
</dict>
</plist>
"#,
            label = escape(&self.label),
            hc = escape(&self.hc.to_string_lossy()),
        )
    }

    /// The socket the core listens on, where `hc` puts it.
    pub fn socket(&self) -> PathBuf {
        let session = self.session.as_deref().unwrap_or("default");
        home().join(".local/state/herdr-core").join(session).join(format!("{session}.sock"))
    }

    pub fn core_is_running(&self) -> bool {
        std::os::unix::net::UnixStream::connect(self.socket()).is_ok()
    }

    /// Writes the plist and loads the job, when either isn't so already.
    pub fn install(&self) -> Result<(), String> {
        let text = self.plist_text();
        let same = std::fs::read_to_string(&self.plist).is_ok_and(|old| old == text);
        let loaded = self.is_loaded();
        if same && loaded {
            return Ok(());
        }
        if !same {
            if let Some(dir) = self.plist.parent() {
                std::fs::create_dir_all(dir).map_err(|e| format!("couldn't create {}: {e}", dir.display()))?;
            }
            crate::persist::write_atomic(&self.plist, &text).map_err(|e| format!("couldn't write {}: {e}", self.plist.display()))?;
        }
        if loaded {
            // A changed plist only counts once loaded again. The core isn't the job's: it keeps running.
            let _ = launchctl(&["bootout", &self.target()]);
        }
        launchctl(&["bootstrap", &domain(), &self.plist.to_string_lossy()])
    }

    /// Starts the job now and waits for its core, up to `wait`. True when the core is up.
    pub fn start_and_wait(&self, wait: Duration) -> bool {
        if self.core_is_running() {
            return true;
        }
        let _ = launchctl(&["kickstart", &self.target()]);
        let deadline = Instant::now() + wait;
        while Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(250));
            if self.core_is_running() {
                return true;
            }
        }
        false
    }

    /// Takes the job away: its plist and its place in launchd. The core keeps running.
    pub fn remove(&self) {
        let _ = launchctl(&["bootout", &self.target()]);
        let _ = std::fs::remove_file(&self.plist);
    }

    fn is_loaded(&self) -> bool {
        Command::new("/bin/launchctl")
            .args(["print", &self.target()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|s| s.success())
    }

    fn target(&self) -> String {
        format!("{}/{}", domain(), self.label)
    }
}

/// Before the app connects: the person's core comes from the login job, started now if it isn't
/// running. Not for private copies (`HERDR_APP_HOME`, or a core of their own), which never touch
/// the person's login items.
pub fn ensure(hc: &Path) {
    if ["HERDR_APP_HOME", "HC_SESSION", "HC_SOCKET"].iter().any(|k| std::env::var_os(k).is_some()) {
        return;
    }
    let job = Job::for_core(hc);
    if let Err(e) = job.install() {
        tracing::warn!("couldn't set up the core's login job: {e}");
        return;
    }
    if !job.start_and_wait(WAIT) {
        tracing::warn!("the core's login job didn't start the core in {}s; connecting starts it", WAIT.as_secs());
    }
}

fn domain() -> String {
    // SAFETY: getuid has no preconditions.
    format!("gui/{}", unsafe { libc::getuid() })
}

fn launchctl(args: &[&str]) -> Result<(), String> {
    let out = Command::new("/bin/launchctl")
        .args(args)
        .stdin(Stdio::null())
        .output()
        .map_err(|e| format!("launchctl {}: {e}", args.join(" ")))?;
    if out.status.success() {
        Ok(())
    } else {
        Err(format!("launchctl {}: {}", args.join(" "), String::from_utf8_lossy(&out.stderr).trim()))
    }
}

fn home() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn job(session: Option<&str>) -> Job {
        Job {
            label: "test.label".into(),
            plist: PathBuf::from("/tmp/x.plist"),
            hc: PathBuf::from("/Users/a b/.local/bin/hc"),
            path_env: "/usr/bin:/opt/x&y".into(),
            session: session.map(String::from),
        }
    }

    #[test]
    fn the_job_starts_the_core_and_leaves_it_running() {
        let text = job(None).plist_text();
        assert!(text.contains("<string>/Users/a b/.local/bin/hc</string>\n        <string>server</string>\n        <string>start</string>"), "{text}");
        assert!(text.contains("<key>AbandonProcessGroup</key>\n    <true/>"), "{text}");
        assert!(text.contains("<key>RunAtLoad</key>\n    <true/>"), "{text}");
        assert!(text.contains("<string>/usr/bin:/opt/x&amp;y</string>"), "{text}");
        assert!(!text.contains("HC_SESSION"), "the person's core is the default session: {text}");
        assert!(text.contains(&format!("<string>{BUNDLE_ID}</string>")), "{text}");
    }

    #[test]
    fn a_private_session_is_passed_on() {
        let text = job(Some("cs-1")).plist_text();
        assert!(text.contains("<key>HC_SESSION</key>\n        <string>cs-1</string>"), "{text}");
        assert!(job(Some("cs-1")).socket().ends_with(".local/state/herdr-core/cs-1/cs-1.sock"));
    }

    /// Against the real launchd and `hc`, with a private label and session. Run by hand:
    /// `cargo test core_service -- --ignored`.
    #[test]
    #[ignore]
    fn a_private_core_comes_from_the_job_and_outlives_it() {
        let hc = crate::core_bin::find(None).expect("hc installed");
        let session = format!("cs-{}", std::process::id());
        let dir = std::env::temp_dir().join(format!("perla-core-service-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let job = Job {
            label: format!("com.example.perla.core-test.{}", std::process::id()),
            plist: dir.join("job.plist"),
            hc,
            path_env: "/usr/bin:/bin".into(),
            session: Some(session.clone()),
        };
        assert!(!job.core_is_running());
        job.install().unwrap();
        let up = job.start_and_wait(Duration::from_secs(25));
        let pid = Command::new("/usr/sbin/lsof").arg("-t").arg(job.socket()).output().unwrap().stdout;
        let pid = String::from_utf8_lossy(&pid).lines().next().unwrap_or_default().to_owned();
        let parent = Command::new("/bin/ps").args(["-o", "ppid=", "-p", &pid]).output().unwrap().stdout;
        // Taking the job away leaves the core running.
        job.remove();
        std::thread::sleep(Duration::from_secs(1));
        let survived = job.core_is_running();
        let _ = Command::new(&job.hc).args(["server", "stop"]).env("HC_SESSION", &session).output();
        let _ = std::fs::remove_dir_all(home().join(".local/state/herdr-core").join(&session));
        let _ = std::fs::remove_dir_all(&dir);
        assert!(up, "the job should start the core");
        assert_eq!(String::from_utf8_lossy(&parent).trim(), "1", "the core should be launchd's, not ours");
        assert!(survived, "the core should outlive the job");
    }
}
