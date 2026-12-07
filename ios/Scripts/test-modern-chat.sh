#!/bin/zsh
# Tests Modern's chats against a private Perla agent and a private Herdr engine: a stand-in Claude
# session with a long history (numbered turns, bulky tool output, so a page holds about a dozen),
# and a sleeping bot with 260 messages. While the test reads back, the script adds a turn every few
# seconds. Nothing here touches the real engine, agent, sessions or bots.
#
#   Scripts/test-modern-chat.sh [simulator-udid]
#
# TURNS=number sets the history's length (default 400). VIDEO=path records the simulator.
# AGENT_PORT, DERIVED_DATA, RESULTS and WATCHDOG as in test-herdr-mode.sh.
set -u

simulator="${1:-6D5758A8-DF7A-4728-A6DC-BE836A517414}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
home="$(mktemp -d /tmp/pc.XXXXXX)"
session="test-chat-$$"
agent_port="${AGENT_PORT:-17890}"
results="${RESULTS:-$repo/build/test-results-chat}"
derived="${DERIVED_DATA:-$repo/build/dd}"
token="$(openssl rand -hex 24)"
session_id="11111111-2222-4333-8444-555555555555"
transcript="$home/.claude/projects/-chatlab/$session_id.jsonl"
agent_pid=""
writer=""

cleanup() {
  [[ -n "$writer" ]] && kill "$writer" 2>/dev/null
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
mkdir -p "$home/.perladev" "$home/.claude/sessions" "$home/.claude/projects/-chatlab" "$home/Projects/chatlab" "$home/Perla/bots/luna/chat"
chmod 700 "$home/.perladev"
print -r -- "{\"token\":\"$token\",\"port\":$agent_port,\"projectRoots\":[\"$home/Projects\"],\"allowLAN\":false}" > "$home/.perladev/config.json"
chmod 600 "$home/.perladev/config.json"

# Adds turns to the transcript as Claude Code writes them: transcript.py <file> <first> <count>
cat > "$home/transcript.py" <<'PY'
import datetime, json, sys, uuid
path, first, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
start = datetime.datetime(2026, 11, 28, 9, 0, 0)
def row(kind, content, n):
    stamp = (start + datetime.timedelta(seconds=20 * n)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    return json.dumps({"type": kind, "uuid": str(uuid.uuid4()), "timestamp": stamp, "message": {"role": kind, "content": content}})
with open(path, "a") as f:
    for n in range(first, first + count):
        tag = f"{n:04d}"
        f.write(row("user", f"Turn {tag}: how should the reconnect logic handle case {n}?", n) + "\n")
        tools, results = [], []
        for k in range(n % 4):
            call = "toolu_" + uuid.uuid4().hex[:20]
            name = ["Read", "Bash", "Grep", "Edit"][(n + k) % 4]
            given = {"file_path": f"/Users/dev/app/Sources/Reconnect{n}_{k}.swift"} if name in ("Read", "Edit") else {"command": f"swift test --filter Reconnect{n}"} if name == "Bash" else {"pattern": f"reconnect{n}"}
            tools.append({"type": "tool_use", "id": call, "name": name, "input": given})
            results.append({"type": "tool_result", "tool_use_id": call, "content": ("line of tool output %d, as long as a real build log tends to be\n" % n) * (160 + 40 * k)})
        if tools:
            f.write(row("assistant", [{"type": "text", "text": f"I'll check the code for turn {tag} first."}] + tools, n) + "\n")
            f.write(row("user", results, n) + "\n")
        body = [f"## Answer {tag}", "", f"For case {n}, keep the socket open while the app is in front and **retry with backoff** when it drops. " * (1 + n % 3), ""]
        if n % 2 == 0:
            body += ["```swift", f"func reconnect{n}(after delay: Duration) async throws {{", "    try await Task.sleep(for: delay)", f"    try await connect(attempt: {n})", "}", "```", ""]
        body += [f"- Step one for {tag}: note the last offset.", f"- Step two for {tag}: ask for what came after it.", f"- Step three for {tag}: `merge` the rows, then show them.", ""]
        if n % 5 == 0:
            body += ["| Attempt | Delay | Result |", "|---|---:|---|", "| 1 | 1 s | retry |", "| 2 | 2 s | retry |", f"| 3 | 4 s | case {n} done |", ""]
        body += [f"That covers turn {tag}. " + "A little more detail on why this ordering is safe, so the answer wraps across several lines on a phone. " * (n % 4)]
        f.write(row("assistant", [{"type": "text", "text": "\n".join(body)}], n) + "\n")
PY
turns="${TURNS:-400}"
python3 -I "$home/transcript.py" "$transcript" 1 "$turns"

# A bot that's asleep, with a chat long enough to need several loads.
python3 -I - "$home/Perla/bots/luna" <<'PY'
import datetime, json, sys, uuid
folder = sys.argv[1]
json.dump({"name": "Luna", "about": "Keeps an eye on chatlab", "brain": "claude", "watches": False, "created": "2026-11-01T08:00:00Z"}, open(folder + "/bot.json", "w"))
start = datetime.datetime(2026, 11, 20, 8, 0, 0)
with open(folder + "/chat/2026-11.jsonl", "w") as f:
    for n in range(1, 261):
        mine = n % 2 == 1
        text = f"Note {n:03d}: what changed in the reconnect code today?" if mine else f"Reply {n:03d}: " + "The retry now backs off and keeps the draft. " * (1 + n % 4) + "\n\n- first point\n- second point"
        f.write(json.dumps({"id": str(uuid.uuid4()), "bot": "luna", "from": "you" if mine else "bot", "text": text,
                            "date": (start + datetime.timedelta(minutes=7 * n)).strftime("%Y-%m-%dT%H:%M:%SZ")}) + "\n")
PY

env -u CLAUDE_CONFIG_DIR HC_SESSION="$session" CFFIXED_USER_HOME="$home" "$agent" serve > "$home/agent.log" 2>&1 &
agent_pid=$!
for _ in {1..40}; do nc -z 127.0.0.1 $((agent_port + 2)) 2>/dev/null && break; sleep 0.5; done
nc -z 127.0.0.1 $((agent_port + 2)) || { echo "The private agent didn't start."; cat "$home/agent.log"; exit 1; }

# The stand-in for Claude Code: says which conversation is its own, as Claude Code does, then waits
# under the name `claude`.
cat > "$home/claude.sh" <<SH2
printf '{"pid": %d, "sessionId": "$session_id"}' \$\$ > "$home/.claude/sessions/\$\$.json"
printf '\033]7501;state=idle:app=claude-code\033\\\\'
printf 'stand-in claude\n'
exec -a claude sleep 9000
SH2

terminal=$(python3 -I - "$agent_port" "$token" "$home/claude.sh" "$home/Projects/chatlab" <<'PY'
import json, socket, sys, uuid
port, token, script, project = int(sys.argv[1]) + 2, sys.argv[2], sys.argv[3], sys.argv[4]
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
chat = call("terminal.run", cwd=project, keep=True, env=env, argv=["zsh", script])["address"]
shell = call("terminal.run", cwd=project, keep=True, env=env)["address"]
def tab(address):
    t = hid("tb")
    return {"id": t, "name": "", "root": {"id": t, "type": "row", "children": [{"id": hid("p"), "type": "block", "content": {"terminal": address}}]}}
call("doc.set", name="herdr-app", value={"spaces": [{"id": hid("sp"), "name": "chatlab", "folder": project, "tabs": [tab(chat), tab(shell)]}]}, version=0)
print(chat)
PY
)
[[ -n "$terminal" ]] || { echo "The private engine didn't start."; cat "$home/agent.log"; exit 1; }
echo "Private agent and engine are up; the stand-in session is terminal $terminal."

# New turns, from the moment the test says it's reading further up.
flag="$home/reading"
( while [[ ! -f "$flag" ]]; do sleep 0.3; done
  for added in {1..14}; do python3 -I "$home/transcript.py" "$transcript" $((turns + added)) 1; sleep 2.5; done ) &
writer=$!

xcrun simctl uninstall "$simulator" com.example.perla 2>/dev/null || true
rm -rf "$results"; mkdir -p "$results"
recorder=""
if [[ -n "${VIDEO:-}" ]]; then xcrun simctl io "$simulator" recordVideo --force "$VIDEO" >/dev/null 2>&1 & recorder=$!; fi

TEST_RUNNER_PERLA_TEST_PAIR_URL="perladev://pair?host=127.0.0.1&port=$agent_port&token=$token" \
TEST_RUNNER_PERLA_TEST_FLAG="$flag" \
TEST_RUNNER_PERLA_TEST_LAST="$(printf %04d "$turns")" \
xcodebuild -project "$repo/PerlaDev.xcodeproj" -scheme PerlaDev -derivedDataPath "$derived" \
  -destination "platform=iOS Simulator,id=$simulator" -skipPackagePluginValidation \
  -resultBundlePath "$results/result.xcresult" -only-testing:PerlaDevUITests/ChatScrollTests test > "$results/test.log" 2>&1 &
tests=$!
( sleep "${WATCHDOG:-600}"; kill "$tests" 2>/dev/null ) &
watchdog=$!
wait "$tests"; result=$?
kill "$watchdog" 2>/dev/null || true
[[ -n "$recorder" ]] && { kill -INT "$recorder"; wait "$recorder" 2>/dev/null; }
grep -E "error:|Executed|TEST (SUCCEEDED|FAILED)" "$results/test.log" | tail -6
exit "$result"
