#!/bin/zsh
# Perla's installer: sets Perla up on this Mac and on your iPhone or iPad, and keeps it up to date.
#
#   ./install.sh               everything: check, make the app yours, the Mac app, the phone app
#   ./install.sh check         only check what's needed
#   ./install.sh mac           build and install the Mac app
#   ./install.sh phone         build and install the phone app on a connected iPhone or iPad
#   ./install.sh update        pull the latest Perla and reinstall what changed
#
#   --bundle-id com.yourname.perla   --team ABCDE12345   asked for the first time when missing
#   --device "Sam's iPhone"          which device, when more than one is connected
#
# Your bundle id and team are kept in .perla/identity and in one local commit marked
# "Perla-Identity", so an update can tell them apart from changes of your own.
setopt no_nomatch
set -uo pipefail
[[ "${LANG:-}${LC_ALL:-}${LC_CTYPE:-}" == *UTF-8* ]] || export LC_CTYPE=en_US.UTF-8

root="$(cd "$(dirname "$0")" && pwd)"
cd "$root"

parts=() bundle="" team="" device="" built=""
while (( $# )); do
  case "$1" in
    check|mac|phone|update|status) parts+=("$1"); shift ;;
    --bundle-id) bundle="${2:?--bundle-id needs a value}"; shift 2 ;;
    --team) team="${2:?--team needs a value}"; shift 2 ;;
    --device) device="${2:?--device needs a name}"; shift 2 ;;
    --built) built="${2:?--built needs a commit}"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) print -r -- "Unknown option: $1 (see ./install.sh --help)" >&2; exit 2 ;;
  esac
done

# ---- looks -----------------------------------------------------------------------------------
tty=0
[[ -t 1 && -r /dev/tty && "${TERM:-dumb}" != dumb ]] && tty=1
if (( tty )); then
  B=$'\e[1m' D=$'\e[2m' R=$'\e[38;5;203m' G=$'\e[38;5;114m' Y=$'\e[38;5;221m' A=$'\e[38;5;183m' O=$'\e[0m' K=$'\e[K'
else
  B= D= R= G= Y= A= O= K=
fi
LOGS="${TMPDIR:-/tmp}/perla-install"
mkdir -p "$LOGS"
child=""
cleanup() { (( tty )) && print -n -- $'\e[?25h'; [[ -n $child ]] && kill $child 2>/dev/null; print; exit 130; }
trap cleanup INT TERM

pad() { local s=""; print -rn -- "${(l:$1:: :)s}"; }

banner() {
  local w=40 bar=""
  bar=${(l:w::─:)bar}
  print
  print -r -- "  ${A}╭${bar}╮${O}"
  print -r -- "  ${A}│${O}  ${A}◉${O} ${B}Perla${O}$(pad $(( w - 9 )))${A}│${O}"
  print -r -- "  ${A}│${O}  ${D}Your Mac in your pocket · $1${O}$(pad $(( w - 28 - ${#1} )))${A}│${O}"
  print -r -- "  ${A}╰${bar}╯${O}"
}

total=0 n=0
step() { (( n++ )); print; print -r -- "  ${A}${B}${n}/${total}${O}  ${B}$*${O}"; }
ok() { print -r -- "      ${G}✓${O} ${(r:16:: :)1}${D}${2:-}${O}"; }
bad() { print -r -- "      ${R}✗${O} ${(r:16:: :)1}${2:-}"; }
note() { print -r -- "      ${Y}!${O} ${(r:16:: :)1}${D}${2:-}${O}"; }
say() { print -r -- "      $*"; }
die() { print; print -r -- "  ${R}${B}Stopped.${O} $*" >&2; print; exit 1; }

clock() { (( $1 < 60 )) && print -n -- "$1s" || printf '%dm %02ds' $(( $1 / 60 )) $(( $1 % 60 )); }

# spin <label> <command…>: runs it with a spinner, the time, and what it's doing now.
# Its output goes to a log, shown when it fails.
spin() {
  local label=$1; shift
  local log="$LOGS/${${label:l}//[^a-z0-9]/-}.log" start=$SECONDS rc
  if (( ! tty )); then
    print -r -- "      … $label"
    "$@" > "$log" 2>&1; rc=$?
  else
    "$@" > "$log" 2>&1 &
    child=$!
    local frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) i=1 cols now detail head room
    print -n -- $'\e[?25l'
    while kill -0 $child 2>/dev/null; do
      cols=$(tput cols 2>/dev/null || print 80)
      now=$(clock $(( SECONDS - start )))
      head="      ${frames[i]} $label  $now"
      detail=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r' | sed -e $'s/\e\\[[0-9;]*m//g' -e 's/^[[:space:]]*//' -E -e 's#/[^ ]*/##g')
      room=$(( cols - ${#head} - 5 ))
      (( room > 8 )) && detail="${detail[1,room]}" || detail=""
      printf '\r      %s%s%s %s  %s%s  %s%s%s' "$A" "${frames[i]}" "$O" "$label" "$D" "$now" "$detail" "$O" "$K"
      i=$(( i % 10 + 1 ))
      sleep 0.08
    done
    wait $child; rc=$?
    child=""
    print -n -- $'\r'"$K"$'\e[?25h'
  fi
  if (( rc == 0 )); then
    print -r -- "      ${G}✓${O} $label  ${D}$(clock $(( SECONDS - start )))${O}"
  else
    print -r -- "      ${R}✗${O} $label"
    print
    { grep -E "error(\[E[0-9]+\])?:|Error:|fatal:|failed" "$log" | sort -u | head -12 } \
      | sed "s/^/        ${D}│${O} /"
    [[ -s "$log" ]] && ! grep -qE "error|Error|fatal|failed" "$log" && tail -n 8 "$log" | sed "s/^/        ${D}│${O} /"
    print -r -- "        ${D}Full log: $log${O}"
  fi
  return $rc
}

# ask <prompt> <default>: a line of text from the keyboard.
ask() {
  local answer
  (( tty )) || { print -r -- "$2"; return; }
  print -rn -- "      ${A}?${O} $1 ${2:+${D}($2)${O} }${A}›${O} " > /dev/tty
  read -r answer < /dev/tty
  print -r -- "${answer:-$2}"
}

# choose <question> <option…>: arrow keys and Return. Sets REPLY to the number picked.
choose() {
  local question=$1; shift
  local opts=("$@") sel=1 key i count=$#
  if (( ! tty || count == 1 )); then REPLY=1; return; fi
  print -r -- "      ${A}?${O} $question ${D}↑↓ and Return${O}"
  print -n -- $'\e[?25l'
  while true; do
    for i in {1..$count}; do
      if (( i == sel )); then print -r -- $'\r'"        ${A}❯ ${B}${opts[i]}${O}$K"
      else print -r -- $'\r'"          ${D}${opts[i]}${O}$K"; fi
    done
    read -rsk1 key < /dev/tty
    case "$key" in
      $'\e') read -rsk2 key < /dev/tty
              case "$key" in '[A') (( sel = sel > 1 ? sel - 1 : count )) ;; '[B') (( sel = sel < count ? sel + 1 : 1 )) ;; esac ;;
      k) (( sel = sel > 1 ? sel - 1 : count )) ;;
      j) (( sel = sel < count ? sel + 1 : 1 )) ;;
      $'\n'|$'\r') break ;;
    esac
    print -n -- $'\e['"${count}A"
  done
  print -n -- $'\e[?25h'
  REPLY=$sel
}

# version_at_least 27.3 27.10 → true
version_at_least() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" == "$1" ]]; }

# ---- 1. what Perla needs ---------------------------------------------------------------------
check() {
  step "Checking what Perla needs"
  local missing=0 v

  if [[ $(uname -s) == Darwin && $(uname -m) == arm64 ]]; then ok "Mac" "Apple silicon, macOS $(sw_vers -productVersion)"
  else bad "Mac" "Perla needs a Mac with Apple silicon"; missing=1; fi

  # Xcode 27.3 or later. If the selected one is older, a newer one that's installed is used.
  v="$(xcodebuild -version 2>/dev/null | awk 'NR==1{print $2}')"
  if [[ -z "$v" ]] || ! version_at_least 27.3 "$v"; then
    local app candidate
    for app in /Applications/Xcode*.app(N); do
      candidate="$(DEVELOPER_DIR="$app/Contents/Developer" xcodebuild -version 2>/dev/null | awk 'NR==1{print $2}')"
      if [[ -n "$candidate" ]] && version_at_least 27.3 "$candidate"; then
        export DEVELOPER_DIR="$app/Contents/Developer"; v="$candidate"; break
      fi
    done
  fi
  if [[ -n "$v" ]] && version_at_least 27.3 "$v"; then ok "Xcode" "$v${DEVELOPER_DIR:+  ·  ${${DEVELOPER_DIR%/Contents/Developer}:t}}"
  else bad "Xcode" "27.3 or later, from the App Store or developer.apple.com/xcode${v:+ (this Mac has $v)}"; missing=1; fi

  if command -v cargo >/dev/null; then
    v="$(rustc --version | awk '{print $2}')"
    if version_at_least 1.85.0 "$v"; then ok "Rust" "$v"; else bad "Rust" "$v is too old: run  rustup update"; missing=1; fi
  else bad "Rust" "install it from https://rustup.rs"; missing=1; fi

  if command -v zig >/dev/null; then
    v="$(zig version)"
    if version_at_least 0.16.0 "$v"; then ok "Zig" "$v"; else bad "Zig" "$v is too old, Perla needs 0.16: brew upgrade zig"; missing=1; fi
  else bad "Zig" "0.16: brew install zig  (or ziglang.org/download)"; missing=1; fi

  # The terminal library is a submodule: fetched here if the clone wasn't --recursive.
  [[ -f mac/vendor/ghostty/build.zig ]] || spin "Fetching the terminal library" git submodule update --init --recursive mac/vendor/ghostty
  if [[ -f mac/vendor/ghostty/build.zig ]]; then ok "Ghostty" "$(git -C mac/vendor/ghostty rev-parse --short HEAD 2>/dev/null)"
  else bad "Ghostty" "run  git submodule update --init --recursive"; missing=1; fi

  if command -v tailscale >/dev/null || [[ -d /Applications/Tailscale.app ]]; then ok "Tailscale" "to reach the Mac from anywhere"
  else note "Tailscale" "not found: get it at tailscale.com to reach the Mac away from home"; fi

  local agents=()
  command -v claude >/dev/null && agents+=("Claude Code")
  command -v codex >/dev/null && agents+=("Codex")
  if (( ${#agents} )); then ok "Agents" "${(j:, :)agents}"
  else note "Agents" "no Claude Code or Codex yet: install one to run agents from your phone"; fi

  (( missing == 0 )) || die "Install what's marked ✗, then run ./install.sh again."
}

# ---- 2. your bundle id and team --------------------------------------------------------------
stored() { [[ -f .perla/identity ]] && sed -n "s/^$1=//p" .perla/identity | head -1; }
placeholders() { git grep -l 'com\.example\.perla' -- ios mac ':!mac/vendor' 2>/dev/null; }

# Apple team ids of the development certificates in this Mac's keychain.
teams_here() {
  security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | sort -u \
    | while read -r name; do
        security find-certificate -c "$name" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null \
          | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p'
      done | sort -u
}

commit_identity() {
  local files=("$@")
  git -c user.name="$(git config user.name || print Perla)" -c user.email="$(git config user.email || print perla@localhost)" \
    commit -q -m "Perla: my bundle id and Apple team" -m "Perla-Identity: $bundle $team" -- "${files[@]}" ios/project.yml ios/PerlaDev.xcodeproj/project.pbxproj
}

identity() {
  step "Making the app yours"
  local files=(${(f)"$(placeholders)"})
  bundle="${bundle:-$(stored bundle)}" team="${team:-$(stored team)}"
  if (( ${#files} == 0 )); then
    ok "Bundle id" "$(sed -n 's/^ *PRODUCT_BUNDLE_IDENTIFIER: \([^ ]*\)$/\1/p' ios/project.yml | head -1)"
    return
  fi
  if [[ -z "$team" || -z "$bundle" ]]; then
    say "${D}The app is signed by your Apple team (an Apple Developer Program membership)."
    say "Your team id is in Xcode ▸ Settings ▸ Accounts, or at developer.apple.com ▸ Membership.${O}"
    print
  fi
  if [[ -z "$team" ]]; then
    local found=(${(f)"$(teams_here)"})
    if (( ${#found} > 1 )); then
      choose "Which Apple team signs Perla?" "${found[@]}"
      team="${found[REPLY]}"
    else
      team="$(ask "Apple team id" "${found[1]:-}")"
    fi
  fi
  if [[ -z "$bundle" ]]; then
    local me="$(id -un | tr -cd 'a-zA-Z0-9' | tr 'A-Z' 'a-z')"
    bundle="$(ask "Bundle id" "com.${me:-yourname}.perla")"
  fi
  ios/Scripts/set-identity.sh "$bundle" "$team" > "$LOGS/identity.log" 2>&1 \
    || { sed "s/^/      /" "$LOGS/identity.log"; die "The bundle id or team wasn't right."; }
  mkdir -p .perla
  print -r -- "bundle=$bundle"$'\n'"team=$team" > .perla/identity
  commit_identity "${files[@]}" || die "Couldn't save your identity in git (see above)."
  ok "Bundle id" "$bundle"
  ok "Team" "$team"
}

# ---- 3. the Mac app --------------------------------------------------------------------------
mac() {
  step "Installing Perla on this Mac"
  [[ -d target ]] || [[ -d mac/target ]] || say "${D}The first build takes a few minutes. Later ones are quick.${O}"
  spin "Building and installing Perla.app" mac/scripts/install-perla || die "The Mac app didn't build."
  ok "Installed" "~/Applications/Perla.app"
  pgrep -xq Perla && note "Running" "quit Perla and open it again to use the new build"
}

# ---- 4. the phone app ------------------------------------------------------------------------
phone() {
  step "Installing Perla on your iPhone or iPad"
  local list="$LOGS/devices.json"
  rm -f "$list"
  xcrun devicectl list devices --json-output "$list" >/dev/null 2>&1
  # Connected iPhones and iPads: "udid<TAB>name<TAB>model".
  local devices=(${(f)"$(python3 -I - "$list" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for d in data.get("result", {}).get("devices", []):
    hw, conn, props = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("platform") == "iOS" and conn.get("tunnelState") == "connected":
        print("\t".join([hw.get("udid") or d["identifier"], props.get("name", "device"), hw.get("marketingName", "")]))
PY
)"})
  [[ -n "$device" ]] && devices=(${(M)devices:#*$'\t'$device$'\t'*})
  if (( ${#devices} == 0 )); then
    bad "Device" "no iPhone or iPad connected${device:+ named \"$device\"}"
    say "${D}Connect it with a cable (or keep it on the same Wi-Fi), unlock it, tap Trust, and turn on"
    say "Settings ▸ Privacy & Security ▸ Developer Mode. Then run  ./install.sh phone"
    say "Or open ios/PerlaDev.xcodeproj, pick the PerlaDev scheme and your device, and press Run.${O}"
    return 1
  fi
  local names=() d
  for d in "${devices[@]}"; do
    local f=("${(@ps:\t:)d}")
    names+=("${f[2]}${f[3]:+  ${D}${f[3]}${O}}")
  done
  choose "Which one?" "${names[@]}"
  local pick=("${(@ps:\t:)devices[REPLY]}")
  local udid="${pick[1]}" name="${pick[2]}"
  ok "Device" "$name"

  local build="$root/ios/build/device"
  if ! spin "Building for $name" xcodebuild -project ios/PerlaDev.xcodeproj -scheme PerlaDev -configuration Release \
      -destination "id=$udid" -derivedDataPath "$build" -allowProvisioningUpdates build; then
    say "${D}About signing: open Xcode ▸ Settings ▸ Accounts, sign in with your team's Apple account,"
    say "then run  ./install.sh phone  again.${O}"
    return 1
  fi
  spin "Installing on $name" xcrun devicectl device install app --device "$udid" "$build/Build/Products/Release-iphoneos/PerlaDev.app" || return 1
  local id="$(sed -n 's/^ *PRODUCT_BUNDLE_IDENTIFIER: \([^ ]*\)$/\1/p' ios/project.yml | head -1)"
  if xcrun devicectl device process launch --device "$udid" "$id" >/dev/null 2>&1; then ok "Opened" "Perla is open on $name"
  else note "Open it" "if iOS says the developer isn't trusted: Settings ▸ General ▸ VPN & Device Management"; fi
}

# ---- updates ---------------------------------------------------------------------------------
# The update since the build at `built` (default: what's checked out). Sets: up base mac_changed phone_changed mine.
survey() {
  GIT_TERMINAL_PROMPT=0 git fetch --quiet origin 2>/dev/null || return 1
  up="$(git rev-parse -q --verify '@{u}')" || return 1
  local from="${built:-HEAD}"
  git cat-file -e "$from^{commit}" 2>/dev/null || from=HEAD
  base="$(git merge-base "$from" "$up")"
  local files="$(git diff --name-only "$base" "$up")"
  # The Mac app carries the agent the phone talks to, built from ios/Agent and PerlaKit.
  mac_changed=0 phone_changed=0
  print -r -- "$files" | grep -qE '^(mac/|ios/Agent/|ios/PerlaKit/)' && mac_changed=1
  print -r -- "$files" | grep -E '^ios/' | grep -qvE '^ios/Agent/' && phone_changed=1
  # Changes of your own: uncommitted edits, or commits other than your identity.
  mine=0
  [[ -n "$(git status --porcelain --untracked-files=no)" ]] && mine=1
  local c
  for c in $(git rev-list "$up..HEAD"); do
    git log -1 --format=%B "$c" | grep -q '^Perla-Identity:' || mine=1
  done
}

# For the Mac app: what's waiting, one key=value a line.
status() {
  survey || { print "error=can't reach the repository"; return 1; }
  print "upstream=$up"
  print "behind=$(git rev-list --count "$base..$up")"
  print "mac=$mac_changed"
  print "phone=$phone_changed"
  print "mine=$mine"
  print "agent=$(command -v claude >/dev/null && print claude || { command -v codex >/dev/null && print codex; })"
  git log --format='change=%s' -8 "$base..$up"
}

update() {
  step "Getting the latest Perla"
  local behind="$(git rev-list --count "$base..$up")"
  if (( behind == 0 )); then ok "Up to date" "$(git rev-parse --short HEAD)"; return 0; fi
  ok "New" "$behind change$( (( behind > 1 )) && print s)"
  git log --format="%s" -5 "$base..$up" | while read -r line; do say "${D}· ${line[1,90]}${O}"; done
  if (( mine )); then
    print
    say "${Y}Your copy has changes of your own.${O} Bring the update in without losing them:"
    say "${D}in Perla, use ${O}Update with Claude${D} (or Codex) on the update notice, or ask your agent here:"
    say "\"merge origin/main and keep my changes, then run ./install.sh mac phone\"${O}"
    exit 3
  fi
  # Your identity commit is set aside, the update comes in, and your identity goes back on top.
  local keep="$(git merge-base HEAD "$up")"
  [[ "$(git rev-parse HEAD)" == "$keep" ]] || git reset -q --keep "$keep" || die "Couldn't set your identity aside."
  spin "Pulling the update" git merge --ff-only "$up" || die "Couldn't pull the update."
  identity
  (( mac_changed )) && mac
  (( phone_changed )) && { phone || return 1; }
  (( mac_changed || phone_changed )) || { print; ok "Nothing to build" "only the README and docs changed"; }
}

# ---- the end ---------------------------------------------------------------------------------
done_box() {
  local w=58 bar=""
  bar=${(l:w::─:)bar}
  print
  print -r -- "  ${G}╭${bar}╮${O}"
  print -r -- "  ${G}│${O}  ${G}${B}Perla is installed.${O}$(pad $(( w - 21 )))${G}│${O}"
  print -r -- "  ${G}│${O}$(pad $w)${G}│${O}"
  local line
  for line in \
    "1  Open Perla on the Mac. Allow Screen Recording and" \
    "   Accessibility when it asks." \
    "2  Settings ▸ Phone: turn on Allow phones to connect." \
    "3  On the phone: scan the QR code with the camera, or" \
    "   type the Mac's name and the 6-digit code."; do
    print -r -- "  ${G}│${O}  ${line}$(pad $(( w - 2 - ${#line} )))${G}│${O}"
  done
  print -r -- "  ${G}│${O}$(pad $w)${G}│${O}"
  line="Later:  ./install.sh update"
  print -r -- "  ${G}│${O}  ${D}${line}${O}$(pad $(( w - 2 - ${#line} )))${G}│${O}"
  print -r -- "  ${G}╰${bar}╯${O}"
  print
}

(( ${#parts} )) || parts=(all)
case "${parts[1]}" in
  status) status; exit $? ;;
  check) total=1; banner "installer"; check ;;
  update)
    survey || die "Couldn't reach the repository (is this Mac online?)."
    total=2
    (( $(git rev-list --count "$base..$up") > 0 && ! mine )) && total=$(( 3 + mac_changed + phone_changed ))
    banner "update"; check; update; exit $? ;;
  all)
    total=4; banner "installer"
    check; identity; mac
    phone_ok=1; phone || phone_ok=0
    done_box
    (( phone_ok )) || { say "${Y}The phone app isn't installed yet:${O} fix the above, then  ./install.sh phone"; exit 1; }
    ;;
  *)
    total=$(( 2 + ${#parts} )); banner "installer"
    check; identity
    failed=0
    (( ${parts[(Ie)mac]} )) && mac
    (( ${parts[(Ie)phone]} )) && { phone || failed=1; }
    exit $failed
    ;;
esac
