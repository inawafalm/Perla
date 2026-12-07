#!/bin/zsh
# Checks bots end to end against a private Perla agent and a private Herdr engine: making one, a
# message reaching its brain, the brain's answer coming back (`perla say`), the reminder when it
# stays silent, news about other agents and only its projects' once it has some, the push, voices
# from providers, speaking through a realtime voice model and a live call (stand-ins for the
# providers here), a bot's own voice messages and its calling you, its wake-ups and their checks,
# questions with answers to tap, pictures, learning a project, its status command, what changed in it,
# your decisions kept, an operator's commands, and putting it to sleep. The brain here is a
# small script standing in for Claude Code, so a run is quick and costs nothing. Nothing touches
# the real engine, agent or bots.
#
#   Scripts/test-bots.sh
#
# AGENT_PORT and DERIVED_DATA as in test-herdr-mode.sh.
set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
home="$(mktemp -d /tmp/pb.XXXXXX)"
session="tbt-$$"
agent_port="${AGENT_PORT:-19988}"
derived="${DERIVED_DATA:-$repo/build/dd-bots}"
token="$(openssl rand -hex 24)"
agent_pid=""

cleanup() {
  [[ -n "$agent_pid" ]] && kill "$agent_pid" 2>/dev/null
  HC_SESSION="$session" hc server stop >/dev/null 2>&1
  # The bots the test deleted, and only those: the paths the agent said it moved them to.
  for bot in echo opera; do
    trashed="$(sed -n "s/.*bots: moved $bot to the Trash: //p" "$home/agent.log" 2>/dev/null | tail -1)"
    [[ "$trashed" == */.Trash/* ]] && rm -rf "$trashed"
  done
  rm -rf "$HOME/.local/state/herdr-core/$session" "$home"
}
trap cleanup EXIT

if lsof -nP -iTCP:"$agent_port" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $agent_port is in use."; exit 1; fi
xcodebuild -project "$repo/PerlaDev.xcodeproj" -scheme PerlaAgent -derivedDataPath "$derived" build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | tail -3
agent="$derived/Build/Products/Debug/perladev-agent"
[[ -x "$agent" ]] || { echo "The agent didn't build."; exit 1; }
mkdir -p "$home/.perladev" "$home/herdr-app"
chmod 700 "$home/.perladev"
print -r -- "{\"token\":\"$token\",\"port\":$agent_port,\"projectRoots\":[],\"allowLAN\":false}" > "$home/.perladev/config.json"
chmod 600 "$home/.perladev/config.json"

# The stand-in brain: says it's an agent, and answers each line typed into it unless told to keep quiet.
cat > "$home/brain.sh" <<'BRAIN'
#!/bin/sh
state() { printf '\033]7501;state=%s:app=fake\033\\' "$1"; }
state idle
while IFS= read -r line; do
  [ -z "$line" ] && continue
  state working
  case "$line" in
    *"keep quiet"*) ;;
    *'call="yes"'*) perla say --call "heard: $line" ;;
    *"voice please"*) perla say --voice "spoken: $line" ;;
    *) perla say "heard: $line" ;;
  esac
  state idle
done
BRAIN
chmod +x "$home/brain.sh"
# It stands in for Claude Code too, which is the brain an operator needs.
print -r -- "{\"programs\":{\"fake\":{\"name\":\"Fake\",\"run\":[\"$home/brain.sh\"]},\"claude\":{\"name\":\"Claude Code\",\"run\":[\"$home/brain.sh\"]}}}" > "$home/herdr-app/programs.json"

# The engine first, so the agent's watcher finds it running.
HC_SESSION="$session" hc server start >/dev/null 2>&1
HC_SESSION="$session" CFFIXED_USER_HOME="$home" HERDR_APP_HOME="$home/herdr-app" PERLADEV_PUSH_DRY_RUN=1 PERLA_RING_SECONDS=3 PERLA_WAKE_SECONDS=1 "$agent" serve > "$home/agent.log" 2>&1 &
agent_pid=$!
for _ in {1..40}; do nc -z 127.0.0.1 $((agent_port + 2)) 2>/dev/null && break; sleep 0.5; done
nc -z 127.0.0.1 $((agent_port + 2)) || { echo "The private agent didn't start."; cat "$home/agent.log"; exit 1; }

HC_SESSION="$session" python3 -I - "$agent_port" "$token" "$home" <<'PY'
import base64, json, os, socket, struct, subprocess, sys, time, uuid
port, token, home = int(sys.argv[1]), sys.argv[2], sys.argv[3]
log_path = home + "/agent.log"

class Agent:
    """Just enough WebSocket to talk to the agent, keeping the events it pushes."""
    def __init__(self):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=30)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall(f"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
        head = b""
        while b"\r\n\r\n" not in head: head += self.s.recv(1)
        assert b" 101 " in head, head
        self.n = 0
        self.events = []
        self.sound = []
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
    def next(self):
        while True:
            op, data = self.message()
            if op == 1: return json.loads(data)
            # A call's sound: four bytes of channel, then samples.
            if op == 2: self.sound.append((struct.unpack(">I", data[:4])[0], data[4:]))
    def send_sound(self, channel, samples):
        data, mask = struct.pack(">I", channel) + samples, os.urandom(4)
        n = len(data)
        head = bytes([0x82]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
        self.s.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
    def happened(self, test, what, seconds=30):
        """The next event that passes `test`, from the events so far or still to come."""
        end = time.time() + seconds
        while True:
            for event in self.events:
                if test(event):
                    self.events.remove(event)
                    return event
            left = end - time.time()
            if left <= 0:
                print(open(log_path).read())
                raise SystemExit(f"FAIL: no {what}")
            self.s.settimeout(left)
            try:
                frame = self.next()
            except (socket.timeout, TimeoutError):
                continue
            finally:
                self.s.settimeout(30)
            if "event" in frame: self.events.append(frame["event"]["_0"])
    def call(self, request):
        self.n += 1
        self.frame(json.dumps({"id": self.n, "request": request}))
        while True:
            frame = self.next()
            if "response" in frame and frame["response"]["id"] == self.n: return frame["response"]["result"]
            if "event" in frame: self.events.append(frame["event"]["_0"])
    def said(self, test, what, seconds=40):
        """The next message in a chat that passes `test`, from the events so far or still to come."""
        end = time.time() + seconds
        while True:
            for event in self.events:
                message = event.get("botMessage", {}).get("_0")
                if message and test(message):
                    self.events.remove(event)
                    return message
            left = end - time.time()
            if left <= 0:
                print(open(log_path).read())
                raise SystemExit(f"FAIL: no {what}")
            self.s.settimeout(left)
            try:
                frame = self.next()
            except (socket.timeout, TimeoutError):
                continue
            finally:
                self.s.settimeout(30)
            if "event" in frame: self.events.append(frame["event"]["_0"])

def hc(*args):
    return subprocess.run(["hc", *args], capture_output=True, text=True).stdout

phone = Agent()
assert "hello" in phone.call({"hello": {"token": token, "role": "phone", "version": 1}})
device = str(uuid.uuid4())
registration = {"device": device, "name": "Test iPhone", "macID": "MAC-1", "environment": "sandbox", "alertToken": "aa" * 32}
phone.call({"pushRegister": {"_0": registration}})
assert "ok" in phone.call({"appState": {"device": device, "foreground": True}})
assert phone.call({"bots": {}}) == {"bots": {"_0": []}}, "a new Mac has no bots"

# Making one writes its folder.
draft = {"name": "Echo", "about": "Says it back", "soul": "You repeat things.", "brain": "fake", "watches": True}
bot = phone.call({"botCreate": {"_0": draft}})["bot"]["_0"]
assert bot["id"] == "echo" and bot["state"] == "asleep" and bot["unread"] == 0, bot
folder = bot["folder"]
assert folder == home + "/Perla/bots/echo", folder
assert open(folder + "/SOUL.md").read().startswith("# Echo\n\nYou repeat things."), "its soul is what was said about it"
assert os.path.isdir(folder + "/journal") and os.path.isfile(folder + "/MEMORY.md") and os.path.isfile(folder + "/bot.json")
print("ok: a new bot has its folder, soul and memory")

# A message starts its brain, reaches it, and its answer comes back as a message.
sent = phone.call({"botSend": {"bot": "echo", "text": "ping"}})["botMessage"]["_0"]
assert sent["from"] == "you" and sent["text"] == "ping", sent
answer = phone.said(lambda m: m["from"] == "bot", "answer from the bot")
assert answer["text"].startswith("heard: <perla from=") and ">ping</perla>" in answer["text"], answer
assert "perla say" in open(folder + "/CLAUDE.md").read() and os.path.isfile(folder + "/AGENTS.md"), "its instructions are written when it starts"
assert os.path.islink(home + "/Perla/bin/perla"), "perla is on its path"
record = json.loads(hc("get", "bot-echo"))
assert record["state"] == "live" and record["labels"].get("perla.bot") == "echo", record
print("ok: a message reaches the brain and its answer comes back")

listed = phone.call({"bots": {}})["bots"]["_0"][0]
assert listed["unread"] == 1 and listed["last"]["text"] == answer["text"] and listed["terminal"] == record["address"], listed
assert listed["state"] in ("idle", "working"), listed
history = phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"]
assert [m["from"] for m in history] == ["you", "bot"], history
assert "ok" in phone.call({"botRead": {"bot": "echo"}})
assert phone.call({"bots": {}})["bots"]["_0"][0]["unread"] == 0, "reading the chat clears the count"
print("ok: the chat is kept, and unread counts what you haven't read")

# In front, nothing was pushed. Away, the next message is.
assert not [l for l in open(log_path) if "push (dry run): alert" in l], "pushed while the app was in front"
assert "ok" in phone.call({"appState": {"device": device, "foreground": False}})

# A voice note is kept beside its message.
voice = base64.b64encode(b"not really audio").decode()
spoken = phone.call({"botSend": {"bot": "echo", "text": "second", "voice": voice, "seconds": 2.5}})["botMessage"]["_0"]
assert spoken["voice"] == 2.5, spoken
answer = phone.said(lambda m: m["from"] == "bot" and "second" in m["text"], "answer to the voice note")
assert 'spoken="yes"' in answer["text"], answer
kept = phone.call({"botVoice": {"bot": "echo", "message": spoken["id"]}})["fileData"]
assert base64.b64decode(kept["data"]) == b"not really audio", kept
time.sleep(1)
pushed = [json.loads(l.split("priority ", 1)[1].split(" ", 1)[1]) for l in open(log_path) if "push (dry run): alert" in l]
assert pushed and pushed[-1]["bot"] == "echo" and pushed[-1]["mac"] == "MAC-1" and pushed[-1]["aps"]["alert"]["title"] == "Echo", pushed
print("ok: a voice note is kept, and an answer is pushed while Perla is closed")

# A turn that ends without a word to you gets one reminder.
phone.call({"botSend": {"bot": "echo", "text": "keep quiet about this"}})
reminded = phone.said(lambda m: m["from"] == "bot" and 'event="reminder"' in m["text"], "reminder after a silent turn")
print("ok: a silent brain is reminded how to reach you")

# It watches: another agent that gets stuck is news for it.
osc = lambda state: f"printf '\\033]7501;state={state}:app=claude-code:title={base64.b64encode(b'Fix the flaky test').decode()}\\033\\\\'"
script = f"{osc('working')}; sleep 2; {osc('blocked')}; exec sleep 600"
hc("run", "--bg", "--name", "worker", "--cwd", "/tmp", "--no-parent", "--label", "herdr.seen=0", "--", "sh", "-c", script)
news = phone.said(lambda m: m["from"] == "bot" and 'event="agents"' in m["text"], "news about the stuck agent", 30)
assert "needs you" in news["text"] and "hc read" in news["text"], news
print("ok: a watching bot hears about an agent that needs someone")

# Hired for a project, it hears about that project's agents and no others.
project = home + "/proj"
os.mkdir(project)
draft = {"name": "Echo", "about": "Says it back", "brain": "fake", "watches": True, "projects": [project]}
# A normal bot given a project works in it, and isn't told to study it.
plain = phone.call({"botUpdate": {"bot": "echo", "draft": draft}})["bot"]["_0"]
assert plain["kind"] == "normal" and plain["projects"] == [project], plain
assert not [m for m in phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"] if "is learning" in m["text"]], "a normal bot was told to learn"
assert phone.call({"botWakes": {"bot": "echo"}}) == {"botWakes": {"_0": []}}, "a normal bot was given a look ahead"
assert "normal bot" in json.dumps(phone.call({"botLearn": {"bot": "echo", "project": project}}))
print("ok: a normal bot given a project isn't told to study it")
hired = phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, kind="super")}})["bot"]["_0"]
assert hired["kind"] == "super" and hired["projects"] == [project], hired
# A super bot given a project is told to learn it, the same way whatever the project is, and looks ahead once a week.
assert hired["learned"] == {} and hired["status"] == {}, hired
phone.said(lambda m: m["from"] == "perla" and m["text"] == "Echo is learning proj, and will tell you what it knows.", "the chat saying it's learning")
phone.said(lambda m: m["from"] == "bot" and 'event="learn"' in m["text"] and f"gave you the project proj: {project}" in m["text"], "the project to learn reaching the brain")
phone.said(lambda m: m["from"] == "bot" and "- MAP.md:" in m["text"], "what to write about it")
ahead = phone.call({"botWakes": {"bot": "echo"}})["botWakes"]["_0"]
assert len(ahead) == 1 and ahead[0]["note"].startswith("Look ahead: read CALENDAR.md") and "daily" in ahead[0]["time"], ahead
assert phone.call({"botWakeRemove": {"bot": "echo", "wake": ahead[0]["id"]}}) == {"botWakes": {"_0": []}}
assert os.path.isdir(folder + "/projects/proj"), "a place for what it learns"
open(folder + "/projects/proj/MAP.md", "w").write("# proj\n")
assert list(phone.call({"bots": {}})["bots"]["_0"][0]["learned"]) == [project], "what it wrote counts as learned"
assert "ok" in phone.call({"botLearn": {"bot": "echo", "project": project}})
phone.said(lambda m: m["from"] == "bot" and 'event="learn"' in m["text"] and "learn the project proj again" in m["text"], "learning it again")
assert phone.call({"botWakes": {"bot": "echo"}}) == {"botWakes": {"_0": []}}, "the look ahead you removed stays removed"
assert "isn't one of" in json.dumps(phone.call({"botLearn": {"bot": "echo", "project": "/tmp"}}))
print("ok: given a project, a bot is told to learn it and to look ahead")
stuck = lambda title: f"printf '\\033]7501;state=working:app=claude-code:title={base64.b64encode(title.encode()).decode()}\\033\\\\'; sleep 2; printf '\\033]7501;state=blocked:app=claude-code:title={base64.b64encode(title.encode()).decode()}\\033\\\\'; exec sleep 600"
hc("run", "--bg", "--name", "elsewhere", "--cwd", "/tmp", "--no-parent", "--label", "herdr.seen=0", "--", "sh", "-c", stuck("Somewhere else"))
time.sleep(12)
hc("run", "--bg", "--name", "inside", "--cwd", project, "--no-parent", "--label", "herdr.seen=0", "--", "sh", "-c", stuck("In the project"))
news = phone.said(lambda m: m["from"] == "bot" and "In the project" in m["text"], "news about the project's agent", 40)
said = phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"]
assert not [m for m in said if "Somewhere else" in m["text"]], "heard about an agent outside its projects"
assert "## Your projects" in open(folder + "/CLAUDE.md").read() and project in open(folder + "/CLAUDE.md").read(), "its instructions name its projects"
assert "## Knowing your projects" in open(folder + "/CLAUDE.md").read(), "a super bot's instructions say how it knows them"
print("ok: hired for a project, it hears about that project's agents only")

# Voices. A stand-in for the providers records what it's asked and answers like them.
import http.server, threading
asked = []
class Provider(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, body, kind="application/json", status=200):
        self.send_response(status); self.send_header("Content-Type", kind); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        asked.append(("GET", self.path, {k.lower(): v for k, v in self.headers.items()}, None))
        if self.path == "/v1/models" and "xi-api-key" in self.headers:
            self.answer(json.dumps([{"model_id": "eleven_v3", "name": "Eleven v3", "can_do_text_to_speech": True, "description": "Most expressive. Slower."},
                                    {"model_id": "eleven_sts", "name": "Speech to Speech", "can_do_text_to_speech": False}]).encode())
        elif self.path == "/v1/models":
            self.answer(json.dumps({"data": [{"id": "gpt-6"}, {"id": "tts-1"}, {"id": "gpt-4o-mini-tts"}]}).encode())
        elif self.path == "/v1/voices":
            self.answer(json.dumps({"voices": [{"voice_id": "v1", "name": "Rachel", "labels": {"gender": "female", "accent": "american"}}]}).encode())
        elif self.path == "/tts/voices":
            self.answer(json.dumps({"voices": [{"voice_id": "eve", "name": "Eve"}]}).encode())
        else:
            self.answer(b"{}", status=404)
    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path in ("/v1/audio/transcriptions", "/v1/speech-to-text"):
            # A recording to write down, as a form: the model, then the file.
            asked.append(("POST", self.path, {k.lower(): v for k, v in self.headers.items()}, raw))
            return self.answer(json.dumps({"text": " What the provider heard. "}).encode())
        body = json.loads(raw)
        headers = {k.lower(): v for k, v in self.headers.items()}
        asked.append(("POST", self.path, headers, body))
        if "wrong" in headers.get("authorization", ""):
            return self.answer(json.dumps({"error": {"message": "Incorrect API key provided."}}).encode(), status=401)
        self.answer(b"ID3" + bytes(200), "audio/mpeg")
provider = http.server.HTTPServer(("127.0.0.1", 0), Provider)
threading.Thread(target=provider.serve_forever, daemon=True).start()
there = f"http://127.0.0.1:{provider.server_port}"

known = phone.call({"voiceProviders": {}})["voiceProviders"]["_0"]
assert [p["id"] for p in known] == ["elevenlabs", "openai", "xai", "custom"] and not any(p["hasKey"] for p in known), known
# Before there's a key, the models to choose from are the known ones, newest first.
offered = phone.call({"voiceModels": {"provider": "elevenlabs"}})["voices"]["_0"]
assert [m["id"] for m in offered][:2] == ["eleven_v4", "eleven_v4_turbo"], offered
assert [m["id"] for m in phone.call({"voiceModels": {"provider": "openai"}})["voices"]["_0"]][:2] == ["gpt-realtime-2.1-mini", "gpt-realtime-2.1"]
assert "Realtime" in known[1]["note"], "what OpenAI's newest models are for is said"
saved = phone.call({"voiceProviderSet": {"provider": "elevenlabs", "key": "sk-eleven-12345678", "baseURL": there}})
eleven = saved["voiceProviders"]["_0"][0]
assert eleven["hasKey"] and eleven["keyHint"] == "…5678" and "sk-eleven" not in json.dumps(saved), saved
assert oct(os.stat(home + "/.perladev/voice.json").st_mode & 0o777) == "0o600", "the keys are readable only by you"
voices = phone.call({"voices": {"provider": "elevenlabs"}})["voices"]["_0"]
assert voices == [{"id": "v1", "name": "Rachel", "detail": "female · american"}], voices
assert asked[-1][:2] == ("GET", "/v1/voices") and asked[-1][2]["xi-api-key"] == "sk-eleven-12345678", asked[-1]
models = phone.call({"voiceModels": {"provider": "elevenlabs"}})["voices"]["_0"]
assert [m["id"] for m in models] == ["eleven_v3"] and models[0]["name"] == "Eleven v3", models
print("ok: a provider's key is saved on the Mac, never sent back, and lists its voices and speech models")

# A bot with a voice: its message is said by the provider the first time it's asked for, then kept.
voiced = phone.call({"botSetVoice": {"bot": "echo", "voice": {"provider": "elevenlabs", "id": "v1", "name": "Rachel"}}})["bot"]["_0"]
assert voiced["voice"]["name"] == "Rachel", voiced
heard = phone.call({"botVoice": {"bot": "echo", "message": news["id"]}})["fileData"]
assert base64.b64decode(heard["data"]).startswith(b"ID3") and heard["name"].endswith(".mp3"), heard["name"]
method, path, headers, body = asked[-1]
assert (method, path) == ("POST", "/v1/text-to-speech/v1?output_format=mp3_44100_128"), path
assert body["model_id"] == "eleven_v4" and "In the project" in body["text"] and headers["xi-api-key"] == "sk-eleven-12345678", body
count = len(asked)
phone.call({"botVoice": {"bot": "echo", "message": news["id"]}})
assert len(asked) == count, "said once, then kept on the Mac"
print("ok: a bot's message is said in its voice once, and kept")

# The other providers are asked the way each one wants.
phone.call({"voiceProviderSet": {"provider": "xai", "key": "xai-key-0001", "baseURL": there}})
assert phone.call({"voices": {"provider": "xai"}})["voices"]["_0"][0]["id"] == "eve"
assert "fileData" in phone.call({"voiceSample": {"voice": {"provider": "xai", "id": "eve", "name": "Eve"}, "text": "**Hi** there"}})
method, path, headers, body = asked[-1]
assert path == "/tts" and body == {"text": "Hi there", "voice_id": "eve", "language": "auto"} and headers["authorization"] == "Bearer xai-key-0001", (path, body)
phone.call({"voiceProviderSet": {"provider": "custom", "key": "any-key-0002", "baseURL": there + "/v1/", "model": "tts-x"}})
assert "fileData" in phone.call({"voiceSample": {"voice": {"provider": "custom", "id": "nova", "name": "nova"}, "text": "Hello"}})
method, path, headers, body = asked[-1]
assert path == "/v1/audio/speech" and body == {"model": "tts-x", "voice": "nova", "input": "Hello", "response_format": "mp3"}, (path, body)
# OpenAI's older speech models still go over its speech API.
phone.call({"voiceProviderSet": {"provider": "openai", "key": "wrong-key-0003", "baseURL": there + "/v1", "model": "gpt-4o-mini-tts"}})
assert [m["id"] for m in phone.call({"voiceModels": {"provider": "openai"}})["voices"]["_0"]] == ["gpt-4o-mini-tts", "tts-1"], "OpenAI's speech models, from its own list, the newest first"
assert phone.call({"voiceModels": {"provider": "xai"}})["voices"]["_0"] == [], "xAI has no model to choose"
refused = phone.call({"voiceSample": {"voice": {"provider": "openai", "id": "alloy", "name": "Alloy"}, "text": "Hello"}})
assert "refused the API key" in refused["error"]["_0"] and "Incorrect API key" in refused["error"]["_0"], refused
assert asked[-1][3]["model"] == "gpt-4o-mini-tts", asked[-1][3]
# A voice note is written down by the provider, whatever the phone made of it; without any words at all it isn't sent.
phone.call({"voiceProviderSet": {"provider": "openai", "key": "any-key-0005"}})
noted = phone.call({"botSend": {"bot": "echo", "text": "", "voice": base64.b64encode(b"a recording").decode(), "seconds": 3}})["botMessage"]["_0"]
assert noted["text"] == "What the provider heard." and noted["voice"] == 3, noted
phone.said(lambda m: m["from"] == "bot" and "What the provider heard." in m["text"], "the answer to the voice note")
method, path, headers, form = asked[-1]
assert path == "/v1/audio/transcriptions" and b"gpt-4o-mini-transcribe" in form and b"a recording" in form and b'filename="note.m4a"' in form, path
gone = phone.call({"voiceProviderSet": {"provider": "openai", "key": ""}})["voiceProviders"]["_0"][1]
phone.call({"voiceProviderSet": {"provider": "elevenlabs", "key": ""}})
silent = phone.call({"botSend": {"bot": "echo", "text": "", "voice": base64.b64encode(b"nothing").decode(), "seconds": 1}})
assert "no words to make out" in silent["error"]["_0"], silent
phone.call({"voiceProviderSet": {"provider": "elevenlabs", "key": "sk-eleven-12345678"}})
assert not gone["hasKey"], gone
assert not any(k in open(log_path).read() for k in ("sk-eleven", "xai-key", "any-key", "wrong-key")), "a key reached the log"
print("ok: xAI, OpenAI and an OpenAI-compatible provider are each asked their own way, a bad key is said plainly, and a voice note is written down")

# Realtime voice. A stand-in for the provider's realtime line: it takes the events a call sends and
# answers as the service does, with sound, what was said, and a tool call.
import hashlib
class Line:
    """One WebSocket connection from the agent, served."""
    def __init__(self, conn):
        self.c = conn
        head = b""
        while b"\r\n\r\n" not in head: head += conn.recv(1)
        lines = head.decode().split("\r\n")
        self.path = lines[0].split(" ")[1]
        self.headers = {l.split(":", 1)[0].lower(): l.split(":", 1)[1].strip() for l in lines[1:] if ":" in l}
        accept = base64.b64encode(hashlib.sha1((self.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        conn.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n".encode())
        self.got, self.closed = [], False
    def read(self, n):
        out = b""
        while len(out) < n:
            chunk = self.c.recv(n - len(out))
            if not chunk: raise ConnectionError
            out += chunk
        return out
    def recv(self):
        b1, b2 = self.read(2)
        n = b2 & 0x7F
        if n == 126: n = struct.unpack(">H", self.read(2))[0]
        elif n == 127: n = struct.unpack(">Q", self.read(8))[0]
        mask = self.read(4)
        data = bytes(b ^ mask[i % 4] for i, b in enumerate(self.read(n)))
        if b1 & 0x0F == 8: raise ConnectionError
        return json.loads(data) if b1 & 0x0F == 1 else None
    def send(self, event):
        data = json.dumps(event).encode(); n = len(data)
        self.c.sendall(bytes([0x81]) + (bytes([n]) if n < 126 else bytes([126]) + struct.pack(">H", n) if n < 65536 else bytes([127]) + struct.pack(">Q", n)) + data)
    def sound(self, samples): self.send({"type": "response.output_audio.delta", "delta": base64.b64encode(samples).decode()})
    def serve(self):
        replies = 0
        try:
            while True:
                event = self.recv()
                if not event: continue
                self.got.append(event)
                kind = event["type"]
                if kind == "session.update":
                    self.send({"type": "session.updated"})
                elif kind == "response.create":
                    replies += 1
                    listens = self.setup()["audio"]["input"]["turn_detection"] is not None
                    self.sound(bytes([replies, 0]) * 1500)
                    if listens: self.send({"type": "response.output_audio_transcript.done", "transcript": "Hey Sam." if replies == 1 else "Here's what I found."})
                    # After the brain's answer, the voice tries the Mac itself: an app that isn't there, so nothing opens.
                    more = [{"type": "function_call", "name": "open_app", "call_id": "c2", "arguments": json.dumps({"name": "No Such App 12345"})},
                            {"type": "function_call", "name": "open_website", "call_id": "c3", "arguments": json.dumps({"url": "file:///etc/passwd"})}] if listens and replies == 2 else []
                    self.send({"type": "response.done", "response": {"output": more}})
                elif kind == "input_audio_buffer.append" and not any(e["type"] == "x-asked" for e in self.got):
                    self.got.append({"type": "x-asked"})
                    self.send({"type": "input_audio_buffer.speech_started"})
                    self.send({"type": "conversation.item.input_audio_transcription.completed", "transcript": "What changed today?"})
                    call = {"type": "function_call", "name": "ask_brain", "call_id": "c1", "arguments": json.dumps({"message": "What changed today?"})}
                    # Announced both ways a provider may: it must be asked once.
                    self.send({"type": "response.function_call_arguments.done", **{k: call[k] for k in ("name", "call_id", "arguments")}})
                    self.send({"type": "response.done", "response": {"output": [call]}})
        except (ConnectionError, OSError):
            self.closed = True
    def setup(self): return next(e for e in self.got if e["type"] == "session.update")["session"]
    def of(self, kind): return [e for e in self.got if e["type"] == kind]
lines = []
listener = socket.socket(); listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); listener.bind(("127.0.0.1", 0)); listener.listen(5)
def accept():
    while True:
        conn, _ = listener.accept()
        line = Line(conn); lines.append(line)
        threading.Thread(target=line.serve, daemon=True).start()
threading.Thread(target=accept, daemon=True).start()
realtime = f"http://127.0.0.1:{listener.getsockname()[1]}/v1"

# A message is said by the newest model, over the realtime line, and comes back as a WAV file.
set_ = phone.call({"voiceProviderSet": {"provider": "openai", "key": "rt-key-00000004", "baseURL": realtime, "model": ""}})["voiceProviders"]["_0"][1]
assert set_["defaultModel"] == "gpt-realtime-2.1-mini" and set_["hasKey"], set_
assert [v["id"] for v in phone.call({"voices": {"provider": "openai"}})["voices"]["_0"]][:2] == ["marin", "cedar"]
said = phone.call({"voiceSample": {"voice": {"provider": "openai", "id": "marin", "name": "Marin"}, "text": "Hello there"}})
assert base64.b64decode(said["fileData"]["data"])[:4] == b"RIFF", said
line = lines[-1]
assert line.path == "/v1/realtime?model=gpt-realtime-2.1-mini" and line.headers["authorization"] == "Bearer rt-key-00000004", line.path
setup = line.setup()
assert setup["type"] == "realtime" and setup["audio"]["output"]["voice"] == "marin" and setup["audio"]["input"]["turn_detection"] is None, setup
assert line.of("conversation.item.create")[0]["item"]["content"][0]["text"] == "Hello there"
print("ok: a message is said by the newest realtime model and comes back as a file")

# A live call: the phone's sound goes to the line and the line's comes back, and what the voice
# doesn't know it asks the bot's brain.
CHANNEL = 0xFFFFFFF0
assert "ok" in phone.call({"callStart": {"bot": "echo"}})
phone.happened(lambda e: e.get("call", {}).get("_0", {}).get("state") == "live", "the call going live")
line = lines[-1]
setup = line.setup()
assert "You are Echo" in setup["instructions"] and "phone call" in setup["instructions"], setup["instructions"][:200]
assert [t["name"] for t in setup["tools"]] == ["ask_brain", "agents_now", "hang_up", "open_app", "quit_app", "open_website", "mac_control"], setup["tools"]
assert setup["audio"]["input"]["transcription"] and "you act on it" in setup["instructions"], setup["instructions"][-900:]
greeting = phone.said(lambda m: m["from"] == "bot" and m["text"] == "Hey Sam.", "the greeting kept in the chat")
assert phone.sound and phone.sound[0] == (CHANNEL, bytes([1, 0]) * 1500), "the voice's sound reaches the phone"
phone.send_sound(CHANNEL, bytes([2, 0]) * 480)
phone.happened(lambda e: "callFlush" in e, "playback stopping when you talk")
phone.said(lambda m: m["from"] == "you" and m["text"] == "What changed today?", "what you said kept in the chat")
assert base64.b64decode(line.of("input_audio_buffer.append")[0]["audio"]) == bytes([2, 0]) * 480, "the phone's sound reaches the line"
phone.happened(lambda e: e.get("call", {}).get("_0", {}).get("isThinking") is True, "the call saying it's thinking")
end = time.time() + 40
while time.time() < end and not [e for e in line.of("conversation.item.create") if e["item"]["type"] == "function_call_output"]: time.sleep(0.3)
outputs = [e["item"] for e in line.of("conversation.item.create") if e["item"]["type"] == "function_call_output"]
if "What changed today?" not in outputs[0]["output"]:
    for m in phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"][-9:]: print("  ", m["from"], "|", m["text"][:110])
    print(open(log_path).read()[-1500:])
assert outputs[0]["call_id"] == "c1" and "heard:" in outputs[0]["output"] and "What changed today?" in outputs[0]["output"], outputs
assert len([o for o in outputs if o["call_id"] == "c1"]) == 1, "the brain is asked once however the call is announced"
end = time.time() + 15
while time.time() < end and len(outputs) < 3:
    time.sleep(0.3)
    outputs = [e["item"] for e in line.of("conversation.item.create") if e["item"]["type"] == "function_call_output"]
said = {o["call_id"]: o["output"] for o in outputs}
assert "no app called No Such App 12345" in said["c2"], said
assert said["c3"] == "That isn't a web address.", "only web pages are opened"
assert "ok" in phone.call({"callEnd": {}})
phone.happened(lambda e: e.get("call", {}).get("_0", {}).get("state") == "ended", "the call ending")
time.sleep(0.5)
assert line.closed, "hanging up closes the line"
assert any(m["from"] == "perla" and m["text"].startswith("Voice call") for m in phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"]), "the chat says there was a call"
assert phone.call({"callStart": {"bot": "nobody"}}).get("error"), "no call with a bot that isn't there"
print("ok: a live call carries sound both ways, keeps what was said, asks the brain, and acts on the Mac")

# The bot's own commands, run as its brain would run them.
def perla(*words):
    env = dict(os.environ, PERLA_BOT="echo", CFFIXED_USER_HOME=home)
    return subprocess.run([home + "/Perla/bin/perla", *words], capture_output=True, text=True, env=env)
def chat(): return phone.call({"botMessages": {"bot": "echo", "limit": 80}})["botMessages"]["_0"]

# A voice message from the bot: its words said in its voice, kept beside the message.
phone.call({"botSend": {"bot": "echo", "text": "a voice please"}})
voiced = phone.said(lambda m: m["from"] == "bot" and m["text"].startswith("spoken:"), "the bot's voice message", 30)
assert voiced["voice"] and voiced["voice"] > 0, voiced
assert base64.b64decode(phone.call({"botVoice": {"bot": "echo", "message": voiced["id"]}})["fileData"]["data"]).startswith(b"ID3"), "its sound is kept"
before = len(chat())
asked_help = perla("say", "--help")
assert asked_help.returncode == 0 and "--voice" in asked_help.stdout and len(chat()) == before, "asking how isn't a message"
assert perla("say", "--loud", "hi").returncode == 2 and len(chat()) == before, "a slip of an option isn't a message"
# Set to answer with voice, everything it says is a voice message.
draft = {"name": "Echo", "about": "Says it back", "brain": "fake", "watches": True, "answers": "voice"}
assert phone.call({"botUpdate": {"bot": "echo", "draft": draft}})["bot"]["_0"]["answers"] == "voice"
phone.call({"botSend": {"bot": "echo", "text": "plain words"}})
always = phone.said(lambda m: m["from"] == "bot" and "plain words" in m["text"], "an answer from a bot set to voice", 40)
assert always["voice"], always
assert "answer with voice messages" in open(folder + "/CLAUDE.md").read(), "it's told how it answers"
phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, answers="natural")}})
print("ok: a bot sends voice messages, always when it's set to")

# Read only is held by Claude Code's rules and the sandbox, so another brain can't be set to it,
# and a bot is never started wider than it was set.
refused = phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, answers="natural", access="readOnly")}})
assert "Claude Code" in json.dumps(refused) and "bot" not in refused, refused
assert phone.call({"bots": {}})["bots"]["_0"][0]["access"] == "full", "a refused change leaves it as it was"
print("ok: read only is refused for a brain it can't be held to")

# The bot calls you. Declined, or not picked up, its words are left as a message; picked up, it says them.
assert perla("call").returncode == 2, "a call needs something to say"
assert "Ringing" in perla("call", "The build broke").stdout
rang = phone.happened(lambda e: e.get("ring", {}).get("_0", {}).get("isRinging") is True, "the phone ringing")["ring"]["_0"]
assert rang["name"] == "Echo" and rang["text"] == "The build broke", rang
assert "ok" in phone.call({"ringAnswer": {"bot": "echo", "accept": False}})
phone.happened(lambda e: e.get("ring", {}).get("_0", {}).get("isRinging") is False, "the ringing stopping")
left = phone.said(lambda m: m["from"] == "bot" and m["text"] == "The build broke", "what it called to say, left as a message", 20)
assert left["voice"], "left as a voice message"
assert any(m["from"] == "perla" and "declined" in m["text"] for m in chat()), "the chat says the call was declined"
perla("call", "Nobody home")
phone.happened(lambda e: e.get("ring", {}).get("_0", {}).get("isRinging") is True, "the phone ringing again")
phone.happened(lambda e: e.get("ring", {}).get("_0", {}).get("isRinging") is False, "ringing out", 15)
phone.said(lambda m: m["from"] == "bot" and m["text"] == "Nobody home", "a missed call's message", 20)
assert any(m["from"] == "perla" and m["text"] == "Missed call from Echo" for m in chat())
perla("call", "Pick up please")
phone.happened(lambda e: e.get("ring", {}).get("_0", {}).get("isRinging") is True, "the phone ringing a third time")
# What the earlier call left behind isn't news about this one.
phone.events = [e for e in phone.events if "call" not in e]
before = len(lines)
assert "ok" in phone.call({"ringAnswer": {"bot": "echo", "accept": True}})
phone.happened(lambda e: e.get("call", {}).get("_0", {}).get("state") == "live", "the answered call going live")
assert len(lines) == before + 1, "picking up opens a line to the voice"
told = lines[-1].setup()["instructions"]
assert "You called" in told and "Pick up please" in told, told[told.find("How to talk"):][:400]
assert "hang_up" in [t["name"] for t in lines[-1].setup()["tools"]]
time.sleep(1)
assert "ok" in phone.call({"callEnd": {}})
time.sleep(1)
assert not any(m["from"] == "bot" and m["text"] == "Pick up please" for m in chat()), "said on the call, it isn't left as a message too"
print("ok: a bot rings you, and leaves its words when you don't pick up")

# Wake-ups: it comes back to something by itself. One that was due once is gone afterwards.
assert perla("wake").returncode == 2 and "perla wake in 15m" in perla("wake", "--help").stdout
unread = perla("wake", "soon", "do it")
assert unread.returncode == 1 and "usage: perla wake" in unread.stdout, unread.stdout
assert perla("wake", "in", "5m").returncode == 1, "a wake-up says what to do then"
made = perla("wake", "in", "2s", "look", "at", "the", "build")
assert made.returncode == 0 and made.stdout.startswith("Set wake-up 1: once, next "), made.stdout
phone.said(lambda m: m["from"] == "bot" and 'event="wake"' in m["text"] and "look at the build" in m["text"], "the wake-up reaching the brain", 20)
assert perla("wake", "ls").stdout.strip() == "No wake-ups set."
perla("wake", "every", "day", "09:00", "morning", "report")
listed = perla("wake", "ls").stdout.strip()
assert listed.startswith("1  every day at 09:00, next ") and listed.endswith("  morning report"), listed
kept = phone.call({"botWakes": {"bot": "echo"}})["botWakes"]["_0"]
assert len(kept) == 1 and kept[0]["note"] == "morning report" and os.path.isfile(home + "/.perladev/bot-echo-wakes.json"), kept
assert phone.call({"botWakeRemove": {"bot": "echo", "wake": 1}}) == {"botWakes": {"_0": []}}
assert perla("wake", "rm", "1").returncode == 1, "there's nothing left to remove"
# With a check, the Mac looks first: quiet, the bot sleeps on; with something to say, it's woken with it.
trouble = home + "/trouble"
check = f"[ -f {trouble} ] && cat {trouble}; true"
assert perla("wake", "--check", check, "in", "2s", "health").returncode == 0
time.sleep(5)
assert not [m for m in chat() if 'event="alarm"' in m["text"]], "a quiet check wakes nobody"
open(trouble, "w").write("CPU 93%\n")
perla("wake", "--check", check, "in", "2s", "health")
# The stand-in brain hears a line at a time, so what the check said is the line after.
alarm = phone.said(lambda m: m["from"] == "bot" and 'event="alarm"' in m["text"], "the check's alarm", 20)
assert "Wake-up 1 (health)" in alarm["text"], alarm
phone.said(lambda m: m["from"] == "bot" and m["text"].startswith("heard: CPU 93%"), "what the check said", 20)
print("ok: a bot wakes itself, once or on a schedule, and a check wakes it only when there's news")

# A question with answers to tap: the tap is saved as yours and reaches the brain; it's answered once.
assert perla("ask", "Ship it?", "--choices", "Ship", "Wait").returncode == 0
question = phone.said(lambda m: m["from"] == "bot" and m.get("choices") == ["Ship", "Wait"], "the question")
assert question["text"] == "Ship it?", question
# What waits for you comes with the list of bots, so the phone can count it.
asked = lambda: [q["text"] for b in phone.call({"bots": {}})["bots"]["_0"] if b["id"] == "echo" for q in b["questions"]]
assert asked() == ["Ship it?"], asked()
assert "error" in phone.call({"botAnswer": {"bot": "echo", "message": question["id"], "choice": "Maybe"}}), "only its own answers"
mine = phone.call({"botAnswer": {"bot": "echo", "message": question["id"], "choice": "Ship"}})["botMessage"]["_0"]
assert mine["from"] == "you" and mine["text"] == "Ship" and mine["answers"] == question["id"], mine
phone.said(lambda m: m["from"] == "bot" and 'answers="Ship it?"' in m["text"] and ">Ship</perla>" in m["text"], "the tap reaching the brain")
assert "answered already" in json.dumps(phone.call({"botAnswer": {"bot": "echo", "message": question["id"], "choice": "Wait"}}))
assert asked() == [], "an answered question no longer waits"
perla("ask", "Sure?")
assert phone.said(lambda m: m["from"] == "bot" and m["text"] == "Sure?", "a yes or no question")["choices"] == ["Yes", "No"]
assert asked() == ["Sure?"], asked()
assert perla("ask", "Which?", "--choices", "a", "b", "c", "d", "e").returncode == 1 and perla("ask").returncode == 2
print("ok: a question shows its answers, and your tap reaches the brain once")

# A picture is kept beside its message and comes back as it was sent; a file that isn't one is refused.
png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")
open(home + "/flyer.png", "wb").write(png)
assert perla("say", "--image", home + "/flyer.png", "the", "flyer").returncode == 0
picture = phone.said(lambda m: m["from"] == "bot" and m.get("image") == "png", "the picture")
assert picture["text"] == "the flyer", picture
assert base64.b64decode(phone.call({"botImage": {"bot": "echo", "message": picture["id"]}})["fileData"]["data"]) == png
open(home + "/notes.png", "w").write("not a picture")
refused = perla("say", "--image", home + "/notes.png")
assert refused.returncode == 1 and "isn't a picture" in refused.stdout, refused.stdout
print("ok: a bot sends a picture, and only a picture")

# How a project stands comes from a status command the Mac runs: proposed by the bot, kept on your yes.
state_sh = home + "/state.sh"
open(state_sh, "w").write('#!/bin/sh\necho "orders 12"\n')
os.chmod(state_sh, 0o755)
assert "No status command yet for: proj" in perla("status").stdout
assert perla("status", "set", "nope", state_sh).returncode == 1 and perla("status", "set", "proj", "./state.sh").returncode == 1
proposed = perla("status", "set", "proj", state_sh)
assert proposed.returncode == 0 and "It isn't set yet" in proposed.stdout, proposed.stdout
offer = phone.said(lambda m: m["from"] == "bot" and m.get("command") == state_sh, "the status command put to you")
assert offer["choices"] == ["Approve", "No"] and offer["text"].startswith("A status command for proj."), offer
assert phone.call({"bots": {}})["bots"]["_0"][0]["status"] == {}, "nothing is kept before your yes"
phone.call({"botAnswer": {"bot": "echo", "message": offer["id"], "choice": "Approve"}})
phone.said(lambda m: m["from"] == "perla" and m["text"] == "Status command set for proj.", "the chat's record of it")
phone.said(lambda m: m["from"] == "bot" and 'event="approved"' in m["text"] and "approved the status command for proj" in m["text"], "the yes reaching the brain")
assert phone.call({"bots": {}})["bots"]["_0"][0]["status"] == {project: state_sh}
assert json.load(open(home + "/.perladev/bots-status.json")) == {"echo": {project: state_sh}}, "kept out of its reach"
stands = perla("status").stdout
assert f"How proj stands now, from {state_sh}:\norders 12" in stands and "No status command" not in stands, stands
# A wake-up arrives with it on top, so the bot starts from what is true now.
perla("wake", "in", "2s", "report")
phone.said(lambda m: m["from"] == "bot" and 'event="wake"' in m["text"] and m["text"].rstrip().endswith("report"), "the wake-up", 20)
phone.said(lambda m: m["from"] == "bot" and m["text"].startswith("heard: orders 12"), "how things stand, with the wake-up", 20)
# You can change it or take it away on the bot's page.
assert "can't be on the list" in json.dumps(phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, status={project: "./state.sh"})}}))
changed = phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, status={project: state_sh + " all"})}})["bot"]["_0"]
assert changed["status"] == {project: state_sh + " all"}, changed
assert phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, status={})}})["bot"]["_0"]["status"] == {}
assert json.load(open(home + "/.perladev/bots-status.json")) == {}
print("ok: a status command is kept on your yes, and a wake-up starts from what it says")

# What changed since it last looked: files in a plain folder, commits and loose work in a repository.
open(project + "/notes.txt", "w").write("first\n")
looked = perla("changes").stdout
assert looked.startswith("proj, the last 7 days:") and looked.rstrip().endswith("  notes.txt"), looked
again = perla("changes", "proj").stdout
assert "since you last looked" in again and "Nothing changed." in again, again
time.sleep(1.2)
git = lambda *words: subprocess.run(["git", "-C", project, "-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", *words], capture_output=True, text=True)
git("init", "-q"); git("add", "notes.txt"); git("commit", "-q", "-m", "Add the notes")
open(project + "/loose.txt", "w").write("x\n")
later = perla("changes").stdout
assert "Commits:" in later and "Add the notes" in later and "Not committed: 1 file" in later and "loose.txt" in later, later
assert perla("changes", "nope").returncode == 1 and "isn't one of your projects" in perla("changes", "nope").stdout
print("ok: a bot is told what changed in its projects since it last looked")

# Every answer you tapped is written down by the Mac, whether the bot notes it or not.
decided = open(folder + "/DECISIONS.md").read()
assert decided.startswith("# Decisions") and 'asked "Ship it?". Answer: Ship' in decided, decided
assert f"asked to run `{state_sh}` (A status command for proj." in decided and decided.rstrip().endswith("Answer: Approve"), decided
print("ok: what you decided is kept")

# An operator acts through the commands you listed, and nothing else. The Mac runs them itself.
def opera(*words):
    env = dict(os.environ, PERLA_BOT="opera", CFFIXED_USER_HOME=home)
    return subprocess.run([home + "/Perla/bin/perla", *words], capture_output=True, text=True, env=env)
tool, tool_log = home + "/tool.sh", home + "/tool.log"
open(tool, "w").write('#!/bin/sh\necho "$*" >> "$(dirname "$0")/tool.log"\necho "did $*"\n')
os.chmod(tool, 0o755)
open(tool_log, "w").close()
operator = {"name": "Opera", "about": "Runs the game", "brain": "claude", "watches": False, "access": "operator",
            "runs": [tool + " cpu"], "asks": [tool + " save", "./nope.sh now"]}
assert "can't be on the list" in json.dumps(phone.call({"botCreate": {"_0": operator}})), "a command from wherever it stands isn't one to hold it to"
operator["asks"] = [tool + " save"]
made = phone.call({"botCreate": {"_0": operator}})["bot"]["_0"]
assert made["id"] == "opera" and made["access"] == "operator" and made["runs"] == [tool + " cpu"] and made["asks"] == [tool + " save"], made
assert json.load(open(home + "/.perladev/bots-operator.json"))["opera"] == {"runs": [tool + " cpu"], "asks": [tool + " save"]}, "its lists are kept out of its reach"
assert "Claude Code" in json.dumps(phone.call({"botUpdate": {"bot": "echo", "draft": dict(draft, answers="natural", access="operator")}})), "another brain can't be held to it"
ran = opera("run", tool, "cpu", "6")
assert ran.returncode == 0 and ran.stdout.strip() == "did cpu 6", ran.stdout
assert opera("run", f"{tool} cpu 7").stdout.strip() == "did cpu 7", "written as one quoted line, too"
assert "isn't on your lists" in opera("run", tool, "drop").stdout
assert "isn't one plain command" in opera("run", f"{tool} cpu; {tool} drop").stdout
# A second command passed as words is only words to the first: nothing else runs.
assert opera("run", tool, "cpu", ";", tool, "drop").stdout.strip() == f"did cpu ; {tool} drop"
assert "set to Operator" in perla("run", tool, "cpu").stdout, "a full bot runs things itself"
assert open(tool_log).read().split("\n")[:2] == ["cpu 6", "cpu 7"] and "drop\n" not in open(tool_log).read().replace(f"{tool} drop", "")
# One that waits for your yes is put to you exactly as it will run, and runs only on Approve.
asked = opera("run", "--why", "Publishes flyer 20", tool, "save", "20")
assert asked.returncode == 0 and "Nothing has run yet" in asked.stdout, asked.stdout
waits = phone.said(lambda m: m["bot"] == "opera" and m.get("command") == tool + " save 20", "the command put to you")
assert waits["choices"] == ["Approve", "No"] and waits["text"] == "Publishes flyer 20", waits
assert "already waiting" in opera("run", tool, "save", "20").stdout
time.sleep(1)
assert "save" not in open(tool_log).read(), "nothing runs before your yes"
phone.call({"botAnswer": {"bot": "opera", "message": waits["id"], "choice": "Approve"}})
phone.said(lambda m: m["bot"] == "opera" and m["from"] == "perla" and m["text"] == f"Ran: {tool} save 20", "the chat's record that it ran", 30)
phone.said(lambda m: m["bot"] == "opera" and m["from"] == "bot" and 'event="approved"' in m["text"] and tool + " save 20" in m["text"], "the yes reaching the brain", 40)
phone.said(lambda m: m["bot"] == "opera" and m["from"] == "bot" and m["text"] == "heard: did save 20", "what it said reaching the brain", 40)
assert "save 20\n" in open(tool_log).read()
rules = json.load(open(home + "/.perladev/bot-opera-readonly.json"))
assert "Bash(perla run *)" in rules["permissions"]["allow"] and "perla run *" in rules["sandbox"]["excludedCommands"], rules
assert any(rule.endswith("/chat/**)") for rule in rules["permissions"]["deny"]), "it can't rewrite what was asked"
assert any(rule.endswith("/DECISIONS.md)") for rule in rules["permissions"]["deny"]), "or what you decided"
assert {"Bash(perla status)", "Bash(perla status *)", "Bash(perla changes)"} <= set(rules["permissions"]["allow"]), rules
assert {"perla status", "perla changes", "perla changes *"} <= set(rules["sandbox"]["excludedCommands"]), rules
told = open(made["folder"] + "/CLAUDE.md").read()
assert "you are an operator" in told and f"      {tool} cpu\n" in told and f"      {tool} save\n" in told, "it's told its commands"
opera("run", tool, "save", "21")
second = phone.said(lambda m: m["bot"] == "opera" and m.get("command") == tool + " save 21", "the second command put to you")
phone.call({"botAnswer": {"bot": "opera", "message": second["id"], "choice": "No"}})
phone.said(lambda m: m["bot"] == "opera" and m["from"] == "bot" and 'event="refused"' in m["text"] and tool + " save 21" in m["text"], "the no reaching the brain", 40)
assert "save 21" not in open(tool_log).read(), "a no runs nothing"
# Its checks are held to the same list.
assert "one of the commands you run on your own" in opera("wake", "--check", tool + " save 1", "in", "2s", "x").stdout
assert opera("wake", "--check", tool + " cpu", "in", "2s", "watch").returncode == 0
phone.said(lambda m: m["bot"] == "opera" and m["from"] == "bot" and m["text"].startswith("heard: did cpu"), "an operator's check", 30)
assert "ok" in phone.call({"botDelete": {"bot": "opera"}})
assert "opera" not in json.load(open(home + "/.perladev/bots-operator.json")) and not os.path.exists(home + "/.perladev/bot-opera-wakes.json")
print("ok: an operator runs its listed commands, asks before the ones that wait for you, and reaches nothing else")

# What the stand-in brain said back to all of that isn't news for what follows.
time.sleep(2)
phone.call({"bots": {}})
phone.events = [e for e in phone.events if "botMessage" not in e]

# Asleep ends its terminal; its files and chat stay.
assert "ok" in phone.call({"botControl": {"bot": "echo", "action": "sleep"}})
end = time.time() + 15
while time.time() < end and phone.call({"bots": {}})["bots"]["_0"][0]["state"] != "asleep": time.sleep(0.5)
assert phone.call({"bots": {}})["bots"]["_0"][0]["state"] == "asleep", "the bot should be asleep"
assert len(phone.call({"botMessages": {"bot": "echo", "limit": 50}})["botMessages"]["_0"]) >= 7
print("ok: asleep, with its chat kept")

# Renaming keeps its folder; deleting moves the folder to the Trash.
renamed = phone.call({"botUpdate": {"bot": "echo", "draft": {"name": "Echo Two", "about": "", "brain": "fake", "watches": False, "model": "big-one"}}})["bot"]["_0"]
assert renamed["model"] == "big-one", renamed
phone.call({"botSend": {"bot": "echo", "text": "again"}})
phone.said(lambda m: m["from"] == "bot" and "again" in m["text"], "answer after the model changed")
started = json.loads(hc("get", "bot-echo"))["argv"]
assert started[-2:] == ["--model", "big-one"], started
cleared = phone.call({"botUpdate": {"bot": "echo", "draft": {"name": "Echo Two", "about": "", "brain": "fake", "watches": False, "model": ""}}})["bot"]["_0"]
assert cleared.get("model") is None, cleared
assert renamed["id"] == "echo" and renamed["name"] == "Echo Two" and not renamed["watches"], renamed
assert renamed["projects"] == [project], "a change that doesn't mention its projects keeps them"
# Normal again, it loses the look ahead Perla set and its status; super again, it looks ahead again.
assert renamed["kind"] == "super", "a change that doesn't mention its kind keeps it"
kinds = lambda kind: phone.call({"botUpdate": {"bot": "echo", "draft": {"name": "Echo Two", "about": "", "brain": "fake", "watches": False, "kind": kind}}})["bot"]["_0"]
ahead = lambda: [w for w in phone.call({"botWakes": {"bot": "echo"}})["botWakes"]["_0"] if w["note"].startswith("Look ahead:")]
assert kinds("normal")["kind"] == "normal" and ahead() == []
assert perla("status").returncode == 1 and "normal bot" in perla("status").stdout
assert kinds("super")["kind"] == "super" and len(ahead()) == 1, "a bot made super again looks ahead again"
assert kinds("normal")["kind"] == "normal" and ahead() == [], "a normal bot keeps no look ahead"
print("ok: normal and super, back and forth")
assert "ok" in phone.call({"botDelete": {"bot": "echo"}})
assert phone.call({"bots": {}}) == {"bots": {"_0": []}} and not os.path.exists(folder), "the bot should be gone"
print("ok: renamed in place, then deleted to the Trash")
print("PASS")
PY
