#!/bin/zsh
# Checks the agent's push decisions against a private Perla agent and a private Herdr engine, with
# pushes logged instead of sent (PERLADEV_PUSH_DRY_RUN). Nothing here touches the real engine or agent,
# and nothing reaches Apple.
#
#   Scripts/test-agent-push.sh
#
# AGENT_PORT and DERIVED_DATA as in test-herdr-mode.sh.
set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
home="$(mktemp -d /tmp/pp.XXXXXX)"
session="tap-$$"
agent_port="${AGENT_PORT:-19978}"
derived="${DERIVED_DATA:-$repo/build/dd-alerts}"
token="$(openssl rand -hex 24)"
agent_pid=""

cleanup() {
  [[ -n "$agent_pid" ]] && kill "$agent_pid" 2>/dev/null
  HC_SESSION="$session" hc server stop >/dev/null 2>&1
  rm -rf "$HOME/.local/state/herdr-core/$session" "$home"
}
trap cleanup EXIT

if lsof -nP -iTCP:"$agent_port" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $agent_port is in use."; exit 1; fi
xcodebuild -project "$repo/PerlaDev.xcodeproj" -scheme PerlaAgent -derivedDataPath "$derived" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | tail -3
agent="$derived/Build/Products/Debug/perladev-agent"
[[ -x "$agent" ]] || { echo "The agent didn't build."; exit 1; }
mkdir -p "$home/.perladev"
chmod 700 "$home/.perladev"
print -r -- "{\"token\":\"$token\",\"port\":$agent_port,\"projectRoots\":[],\"allowLAN\":false}" > "$home/.perladev/config.json"
chmod 600 "$home/.perladev/config.json"

# The engine first, so the agent's watcher finds it running.
HC_SESSION="$session" hc server start >/dev/null 2>&1
HC_SESSION="$session" CFFIXED_USER_HOME="$home" PERLADEV_PUSH_DRY_RUN=1 "$agent" serve > "$home/agent.log" 2>&1 &
agent_pid=$!
for _ in {1..40}; do nc -z 127.0.0.1 $((agent_port + 2)) 2>/dev/null && break; sleep 0.5; done
nc -z 127.0.0.1 $((agent_port + 2)) || { echo "The private agent didn't start."; cat "$home/agent.log"; exit 1; }

python3 -I - "$agent_port" "$token" "$home/agent.log" <<'PY'
import base64, json, os, socket, struct, sys, time, uuid
port, token, log_path = int(sys.argv[1]), sys.argv[2], sys.argv[3]

class Agent:
    """Just enough WebSocket to talk to the agent."""
    def __init__(self):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=20)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall(f"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
        head = b""
        while b"\r\n\r\n" not in head: head += self.s.recv(1)
        assert b" 101 " in head, head
        self.n = 0
    def frame(self, text):
        data, mask = text.encode(), os.urandom(4)
        n = len(data)
        head = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n) if n < 65536 else bytes([0x80 | 127]) + struct.pack(">Q", n))
        self.s.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
    def read(self, n):
        out = b""
        while len(out) < n: out += self.s.recv(n - len(out))
        return out
    def message(self):
        b1, b2 = self.read(2)
        n = b2 & 0x7F
        if n == 126: n = struct.unpack(">H", self.read(2))[0]
        elif n == 127: n = struct.unpack(">Q", self.read(8))[0]
        return b1 & 0x0F, self.read(n)
    def call(self, request):
        self.n += 1
        self.frame(json.dumps({"id": self.n, "request": request}))
        while True:
            op, data = self.message()
            if op != 1: continue
            frame = json.loads(data)
            if "response" in frame and frame["response"]["id"] == self.n: return frame["response"]["result"]

class Engine:
    """Herdr's engine through the agent's relay, as the phone reaches it."""
    def __init__(self):
        self.s = socket.create_connection(("127.0.0.1", port + 2), timeout=40)
        self.f = self.s.makefile("rb")
        self.s.sendall((json.dumps({"token": token}) + "\n").encode())
        assert json.loads(self.f.readline()).get("ok"), "relay refused"
        self.n = 0
    def call(self, method, **params):
        self.n += 1
        self.s.sendall((json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params}) + "\n").encode())
        reply = json.loads(self.f.readline())
        assert "error" not in reply, reply
        return reply["result"]

def pushes():
    return [json.loads(line.split("priority ", 1)[1].split(" ", 1)[1]) | {"_type": line.split("push (dry run): ")[1].split(" ")[0]}
            for line in open(log_path) if "push (dry run): " in line]

def wait_for(test, what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        found = [p for p in pushes() if test(p)]
        if found: return found
        time.sleep(0.3)
    print(open(log_path).read())
    raise SystemExit(f"FAIL: no {what}")

phone = Agent()
assert "hello" in phone.call({"hello": {"token": token, "role": "phone", "version": 1}})
device = str(uuid.uuid4())
registration = {"device": device, "name": "Test iPhone", "macID": "MAC-1", "environment": "sandbox",
                "alertToken": "aa" * 32, "activityStartToken": "bb" * 32, "widgetToken": "cc" * 32}
assert phone.call({"pushRegister": {"_0": registration}}) == {"text": {"_0": "on"}}, "the Mac should say it can push" 
assert "ok" in phone.call({"appState": {"device": device, "foreground": True}})

engine = Engine()
osc = lambda state, title: f"printf '\\033]7501;state={state}:app=claude-code:title={base64.b64encode(title.encode()).decode()}\\033\\\\'"
script = f"{osc('working', 'Fix the flaky test')}; sleep 3; {osc('blocked', 'Fix the flaky test')}; sleep 6; {osc('working', 'Fix the flaky test')}; sleep 2; {osc('idle', 'Fix the flaky test')}; exec sleep 600"
env = {"TERM": "xterm-256color", "TERM_PROGRAM": "herdr"}
address = engine.call("terminal.run", cwd="/tmp", keep=True, env=env, argv=["sh", "-c", script], labels={"herdr.seen": "0"})["address"]
tab = lambda a: {"id": "tb1", "name": "", "root": {"id": "tb1", "type": "row", "children": [{"id": "p1", "type": "block", "content": {"terminal": a}}]}}
engine.call("doc.set", name="herdr-app", value={"spaces": [{"id": "sp1", "name": "demo", "folder": "/tmp", "tabs": [tab(address)]}]}, version=0)

# In front: no notification, and no Live Activity started from the Mac.
time.sleep(1.5)
board = phone.call({"agentBoard": {}})
assert board["agentBoard"]["_0"]["working"] == 1, board
assert board["agentBoard"]["_0"]["agents"][0]["space"] == "demo", board
print("ok: the widget's board reads 1 working in demo")
time.sleep(3)
assert not [p for p in pushes() if p["_type"] == "alert"], "pushed while the app was in front"
assert not [p for p in pushes() if p["aps"].get("event") == "start"], "started a Live Activity while the app was in front"
print("ok: nothing pushed while Perla was in front")

# Leaves the front while the agent waits: the next change pushes.
assert "ok" in phone.call({"appState": {"device": device, "foreground": False}})
done = wait_for(lambda p: p["_type"] == "alert" and "is done" in p["aps"]["alert"]["title"], "done alert", 20)
alert = done[0]
assert alert["aps"]["alert"]["title"] == "demo · Fix the flaky test is done", alert
assert alert["mac"] == "MAC-1" and alert["terminal"] == address, alert
print("ok: 'demo · Fix the flaky test is done' with a link to", address)
start = wait_for(lambda p: p["aps"].get("event") == "start", "Live Activity start")[0]
assert start["aps"]["attributes-type"] == "AgentsActivityAttributes" and start["aps"]["attributes"]["macID"] == "MAC-1", start
print("ok: push-to-start the Live Activity:", start["aps"]["alert"]["body"])

# A second agent that needs you, while away.
script2 = f"{osc('working', 'Migrate the db')}; sleep 2; {osc('blocked', 'Migrate the db')}; exec sleep 600"
second = engine.call("terminal.run", cwd="/tmp", keep=True, env=env, argv=["sh", "-c", script2], labels={"herdr.seen": "0"})["address"]
needs = wait_for(lambda p: p["_type"] == "alert" and "needs you" in p["aps"]["alert"]["title"], "needs-you alert", 20)[0]
assert needs["aps"]["interruption-level"] == "time-sensitive" and needs["terminal"] == second, needs
print("ok:", needs["aps"]["alert"]["title"])

# The phone sends its activity's token: updates go there.
assert "text" in phone.call({"pushRegister": {"_0": registration | {"activityToken": "dd" * 32}}})
engine.call("terminal.kill", terminal=second)
update = wait_for(lambda p: p["aps"].get("event") == "update", "Live Activity update")[-1]
print("ok: Live Activity update:", {k: update["aps"]["content-state"][k] for k in ("needsYou", "working", "done")})

# Unpairing forgets the phone.
assert "ok" in phone.call({"pushUnregister": {"device": device}})
config = json.load(open(os.path.join(os.path.dirname(log_path), ".perladev", "config.json")))
assert not config.get("pushDevices"), config
print("ok: unregistering forgets the phone's tokens")
PY
result=$?
grep -E "push:|failed" "$home/agent.log" | grep -v "dry run" | head -5
exit $result
