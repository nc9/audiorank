#!/bin/zsh
# Build ~/Applications/AudioRank.app and (re)load its login agent.
#   ./build.sh            build + install + start at login
#   ./build.sh --no-load  build only
set -euo pipefail
src=${0:A:h}
app=~/Applications/AudioRank.app
label=com.nik.audiorank
mkdir -p $app/Contents/MacOS
cp $src/Info.plist $app/Contents/Info.plist
swiftc -O $src/Sources/main.swift -o $app/Contents/MacOS/AudioRank -framework AppKit -framework CoreAudio
codesign -s - --force $app >/dev/null 2>&1
echo "built $app"
[[ ${1:-} == --no-load ]] && exit 0

plist=~/Library/LaunchAgents/$label.plist
sed "s#__APP__#$app#g; s#__LOG__#$HOME/Library/Logs/audiorank.log#g" $src/launchagent.plist > $plist
launchctl bootout gui/$(id -u)/$label 2>/dev/null || true
launchctl bootstrap gui/$(id -u) $plist
echo "loaded $label (starts at login; log: ~/Library/Logs/audiorank.log)"
