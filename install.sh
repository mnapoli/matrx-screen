#!/bin/sh
# Installs matrx-screen for this user and starts it now and at each login. To remove it: install.sh --remove
# In a copy of the repository it builds the program; alone, it downloads the last release.
set -e
release=https://github.com/mnapoli/matrx-screen/releases/latest/download/matrx-screen
here=$(cd "$(dirname "$0")" && pwd)
label=fr.mnapoli.matrx-screen
bin="$HOME/.local/bin/matrx-screen"
plist="$HOME/Library/LaunchAgents/$label.plist"
log="$HOME/Library/Logs/matrx-screen.log"
domain="gui/$(id -u)"

if [ "$1" = "--remove" ]; then
    launchctl bootout "$domain/$label" 2>/dev/null || true
    rm -f "$bin" "$plist" "$log"
    rm -rf "$HOME/Library/Application Support/matrx-screen"
    echo "Removed."
    exit
fi

mkdir -p "$(dirname "$bin")" "$(dirname "$plist")" "$(dirname "$log")"
if [ -f "$here/main.swift" ]; then
    "$here/build.sh"
    cp "$here/matrx-screen" "$bin.new"
else
    curl -fsSL "$release" -o "$bin.new"
fi
chmod 755 "$bin.new"
codesign --verify "$bin.new"

launchctl bootout "$domain/$label" 2>/dev/null || true
mv -f "$bin.new" "$bin"
: > "$log"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$bin</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardOutPath</key><string>$log</string>
    <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
PLIST
# The previous one can take a moment to leave
for try in 1 2 3 4 5; do
    launchctl bootstrap "$domain" "$plist" 2>/dev/null && break
    [ $try = 5 ] && { echo "launchctl could not start it"; exit 1; }
    sleep 1
done
echo "Installed and started. Log: $log"
