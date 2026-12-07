#!/bin/zsh
# Regenerates PerlaDev.xcodeproj from project.yml. Run after adding or moving files.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
# Only our two schemes, PerlaDev and PerlaAgent: no extra ones for each package library.
settings="PerlaDev.xcodeproj/project.xcworkspace/xcshareddata/WorkspaceSettings.xcsettings"
mkdir -p "$(dirname "$settings")"
cat > "$settings" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>IDEWorkspaceSharedSettings_AutocreateContextsIfNeeded</key>
	<false/>
</dict>
</plist>
PLIST
