#!/bin/zsh
# Tests Herdr mode in Perla Dev against a private Perla agent and a private Herdr engine.
# Nothing here touches the real engine, agent or their settings.
#
#   Scripts/test-herdr-mode.sh [simulator-udid]
#
# ONLY_TEST=testName runs one Herdr mode test; ONLY_CLASS=TestClass runs one class (HerdrModeTests, SiriIntentTests,
# TerminalScreenTests). VIDEO=path records the simulator while it runs.
# WATCHDOG=seconds limits the test run (default 600). AGENT_PORT, DERIVED_DATA and RESULTS let two runs
# go at once on different simulators.
set -u

simulator="${1:-6D5758A8-DF7A-4728-A6DC-BE836A517414}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
home="$(mktemp -d /tmp/ph.XXXXXX)"
session="test-ios-$$"
agent_port="${AGENT_PORT:-17878}"
results="${RESULTS:-$repo/build/test-results}"
derived="${DERIVED_DATA:-$repo/build/dd}"
token="$(openssl rand -hex 24)"
agent_pid=""

cleanup() {
  [[ -n "$agent_pid" ]] && kill "$agent_pid" 2>/dev/null
  HC_SESSION="$session" hc server stop >/dev/null 2>&1
  rm -rf "$HOME/.local/state/herdr-core/$session" "$home"
  xcrun simctl uninstall "$simulator" com.example.perla 2>/dev/null || true
}
trap cleanup EXIT

if lsof -nP -iTCP:"$agent_port" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $agent_port is in use."; exit 1; fi

xcodebuild -project "$repo/PerlaDev.xcodeproj" -scheme PerlaAgent -derivedDataPath "$derived" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | tail -3
agent="$derived/Build/Products/Debug/perladev-agent"
[[ -x "$agent" ]] || { echo "The agent didn't build."; exit 1; }
mkdir -p "$home/.perladev" "$home/Projects/sample-app"
chmod 700 "$home/.perladev"
git -C "$home/Projects/sample-app" init -q
print -r -- "{\"token\":\"$token\",\"port\":$agent_port,\"projectRoots\":[\"$home/Projects\"],\"allowLAN\":false}" > "$home/.perladev/config.json"
chmod 600 "$home/.perladev/config.json"

HC_SESSION="$session" CFFIXED_USER_HOME="$home" "$agent" serve > "$home/agent.log" 2>&1 &
agent_pid=$!
for _ in {1..40}; do nc -z 127.0.0.1 $((agent_port + 2)) 2>/dev/null && break; sleep 0.5; done
nc -z 127.0.0.1 $((agent_port + 2)) || { echo "The private agent didn't start."; cat "$home/agent.log"; exit 1; }

# A stand-in for Claude Code asking permission, for answering from the inbox: it asks, says it's
# blocked, shows the key it got, then asks a shorter question (for the banner) and shows that key too.
cat > "$home/answerer.sh" <<'SH'
status() { printf '\033]7501;state=%s:app=claude-code\033\\' "$1"; }
printf '⏺ Clearing the old build first.\n\n'
printf '────────────────────────────────────────────────────────────\n'
printf ' Bash command\n\n   rm -rf build\n   Remove the old build folder\n\n'
printf ' Do you want to proceed?\n ❯ 1. Yes\n'
printf "   2. Yes, and don't ask again for rm commands in sample-app\n"
printf '   3. No, and tell Claude what to do differently (esc)\n\n'
printf ' Esc to cancel · Tab to add additional instructions\n'
stty -icanon -echo
status blocked
key=$(dd bs=1 count=1 2>/dev/null)
printf '\033[2J\033[H'
printf 'first-answer-%s\n' "$key"
status working
sleep 4
printf '\n Run the tests now?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel\n'
status blocked
key=$(dd bs=1 count=1 2>/dev/null)
printf 'second-answer-%s\n' "$key"
status idle
exec sleep 900
SH

# A space with a shell and a waiting agent, and one with the answerer and a shell in a project
# folder, made through the phone's own route.
read -r terminal answerer waiter < <(python3 -I - "$agent_port" "$token" "$home/answerer.sh" "$home/Projects/sample-app" <<'PY'
import json, socket, sys, uuid
port, token, answerer, project = int(sys.argv[1]) + 2, sys.argv[2], sys.argv[3], sys.argv[4]
s = socket.create_connection(("127.0.0.1", port), timeout=40)
f = s.makefile("rb")
s.sendall((json.dumps({"token": token}) + "\n").encode())
assert json.loads(f.readline()).get("ok"), "relay refused"
n = 0
def call(method, **params):
    global n
    n += 1
    s.sendall((json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params}) + "\n").encode())
    reply = json.loads(f.readline())
    assert "error" not in reply, reply
    return reply["result"]
hid = lambda p: p + uuid.uuid4().hex
env = {"TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "herdr"}
shell = call("terminal.run", cwd="/tmp", keep=True, env=env, size={"cols": 200, "rows": 50})["address"]
waiter = "printf '\\033]7501;state=blocked:app=claude-code\\033\\\\'; printf 'Do you want to proceed?\\n 1. Yes\\n 2. No\\n Esc to cancel\\n'; exec sleep 900"
agent = call("terminal.run", cwd="/tmp", keep=True, env=env, argv=["sh", "-c", waiter])["address"]
def tab(address):
    t = hid("tb")
    return {"id": t, "name": "", "root": {"id": t, "type": "row", "children": [{"id": hid("p"), "type": "block", "content": {"terminal": address}}]}}
asker = call("terminal.run", cwd=project, keep=True, env=env, argv=["sh", answerer])["address"]
project_shell = call("terminal.run", cwd=project, keep=True, env=env)["address"]
doc = {"spaces": [
    {"id": hid("sp"), "name": "demo", "folder": "/tmp", "tabs": [tab(shell), tab(agent)]},
    {"id": hid("sp"), "name": "answers", "folder": project, "tabs": [tab(asker), tab(project_shell)]},
]}
call("doc.set", name="herdr-app", value=doc, version=0)
print(shell, asker, agent)
PY
)
[[ -n "$terminal" ]] || { echo "The private engine didn't start."; cat "$home/agent.log"; exit 1; }
echo "Private agent and engine are up; test terminal $terminal."

xcrun simctl uninstall "$simulator" com.example.perla 2>/dev/null || true
rm -rf "$results"; mkdir -p "$results"
only=()
[[ -n "${ONLY_CLASS:-}" ]] && only=("-only-testing:PerlaDevUITests/$ONLY_CLASS")
[[ -n "${ONLY_TEST:-}" ]] && only=("-only-testing:PerlaDevUITests/HerdrModeTests/$ONLY_TEST")
recorder=""
if [[ -n "${VIDEO:-}" ]]; then xcrun simctl io "$simulator" recordVideo --force "$VIDEO" >/dev/null 2>&1 & recorder=$!; fi

TEST_RUNNER_PERLA_TEST_PAIR_URL="perladev://pair?host=127.0.0.1&port=$agent_port&token=$token" \
TEST_RUNNER_PERLA_TEST_TERMINAL="$terminal" \
TEST_RUNNER_PERLA_TEST_ANSWERER="$answerer" \
xcodebuild -project "$repo/PerlaDev.xcodeproj" -scheme PerlaDev -derivedDataPath "$derived" \
  -destination "platform=iOS Simulator,id=$simulator" -skipPackagePluginValidation \
  -resultBundlePath "$results/result.xcresult" "${only[@]}" test > "$results/test.log" 2>&1 &
tests=$!
( sleep "${WATCHDOG:-600}"; kill "$tests" 2>/dev/null ) &
watchdog=$!
wait "$tests"; result=$?
kill "$watchdog" 2>/dev/null || true
[[ -n "$recorder" ]] && { kill -INT "$recorder"; wait "$recorder" 2>/dev/null; }
grep -E "error:|Executed|TEST (SUCCEEDED|FAILED)" "$results/test.log" | tail -6
# Checked even when a test failed, so a failure elsewhere still says whether the answers arrived.
answer_test=no
if [[ -n "${ONLY_TEST:-}" ]]; then [[ "$ONLY_TEST" == testQuickAnswersAndFolders ]] && answer_test=yes
elif [[ -z "${ONLY_CLASS:-}" || "$ONLY_CLASS" == HerdrModeTests ]]; then answer_test=yes; fi
if [[ $answer_test == yes ]]; then
  screen="$(HC_SESSION="$session" hc read "$answerer")"
  print -r -- "$screen" | grep -q "first-answer-2" || { echo "The choice tapped in the inbox didn't reach the agent."; print -r -- "$screen"; exit 1; }
  print -r -- "$screen" | grep -q "second-answer-2" || { echo "The choice tapped in the banner didn't reach the agent."; print -r -- "$screen"; exit 1; }
  echo "Both choices tapped on the phone reached the agent."
fi
[[ $result -eq 0 ]] || exit "$result"

# The Siri commands (SiriIntentTests): the answer given to the demo space's waiting agent reached it,
# and the command asked for ran in the project. The agent only sleeps, so its terminal shows the key.
if [[ -z "${ONLY_TEST:-}" && ( -z "${ONLY_CLASS:-}" || "$ONLY_CLASS" == SiriIntentTests ) ]]; then
  HC_SESSION="$session" hc read "$waiter" | grep -q "^ *2" || { echo "The answer given through Siri didn't reach the agent."; HC_SESSION="$session" hc read "$waiter"; exit 1; }
  [[ -f "$home/Projects/sample-app/siri-ran" ]] || { echo "The command run through Siri didn't run in the project."; exit 1; }
  echo "The answer and the command given through Siri reached the Mac."
fi

typed_test=no
if [[ -n "${ONLY_TEST:-}" ]]; then [[ "$ONLY_TEST" == testHerdrLayoutAndATerminalThatWorks ]] && typed_test=yes
elif [[ -z "${ONLY_CLASS:-}" || "$ONLY_CLASS" == HerdrModeTests ]]; then typed_test=yes; fi
if [[ $typed_test == yes ]]; then
  HC_SESSION="$session" hc read "$terminal" | grep -q "herdr-mode-ok-2" || { echo "The command typed on the phone didn't run."; exit 1; }
  echo "The command typed on the phone ran in the private engine."
fi
