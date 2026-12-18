#!/bin/sh
# Builds xdr-boost, installs it in ~/.local/bin and starts it at each login.
set -eu

cd "$(dirname "$0")"
LABEL=local.xdr-boost
BIN="$HOME/.local/bin/xdr-boost"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/xdr-boost.log"

swiftc -O -swift-version 5 main.swift -o xdr-boost

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# Wait until launchd has removed the old agent, or the new start fails.
while launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; do sleep 0.2; done

mkdir -p "$HOME/.local/bin" "$HOME/Library/LaunchAgents"
cp xdr-boost "$BIN"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>$BIN</string><string>run</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed: $BIN (log: $LOG)"
