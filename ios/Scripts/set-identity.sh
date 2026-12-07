#!/bin/zsh
# Makes the iPhone and iPad app yours: your bundle id and your Apple team, everywhere they appear
# (the Xcode project, entitlements, the app group, push topics, the Mac side that names the agent).
#
#   ios/Scripts/set-identity.sh <bundle id> <team id>
#   ios/Scripts/set-identity.sh com.yourname.perla ABCDE12345
#
# Your team id is in Xcode ▸ Settings ▸ Accounts, or at developer.apple.com ▸ Membership.
# Run it once, from a fresh clone. The app uses push notifications and an app group, so the team
# needs an Apple Developer Program membership.
set -euo pipefail

new="${1:?usage: set-identity.sh <bundle id, e.g. com.yourname.perla> <team id>}"
team="${2:?usage: set-identity.sh <bundle id> <team id>}"
[[ "$new" =~ '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' ]] || { echo "\"$new\" isn't a bundle id (like com.yourname.perla)." >&2; exit 2; }
[[ "$team" =~ '^[A-Z0-9]{10}$' ]] || { echo "\"$team\" isn't a team id (10 letters and digits)." >&2; exit 2; }

root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
files=(${(f)"$(git grep -l 'com\.example\.perla' -- ios mac ':!mac/vendor' || true)"})
(( ${#files} )) || { echo "Nothing to change: the ids were set already." >&2; exit 1; }

for f in $files; do
  NEW="$new" perl -pi -e 's/com\.example\.perla/$ENV{NEW}/g' "$f"
done
TEAM="$team" perl -pi -e 's/DEVELOPMENT_TEAM: ""  # your Apple team ID/DEVELOPMENT_TEAM: $ENV{TEAM}/; s/bundleIdPrefix: com\.example$/bundleIdPrefix: '"${new%.*}"'/' ios/project.yml
TEAM="$team" perl -pi -e 's/DEVELOPMENT_TEAM = "";/DEVELOPMENT_TEAM = $ENV{TEAM};/; s/DevelopmentTeam = "";/DevelopmentTeam = $ENV{TEAM};/' ios/PerlaDev.xcodeproj/project.pbxproj

echo "Set the bundle id to $new and the team to $team in ${#files} files."
echo "Open ios/PerlaDev.xcodeproj, pick the PerlaDev scheme and your device, and run."
