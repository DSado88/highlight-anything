#!/bin/zsh
# Lets the Highlight Anything Chrome extension (extension/) talk to the app: registers build/hl as
# Chrome's native messaging host for it. Then load the extension once: chrome://extensions →
# Developer mode → Load unpacked → choose the extension folder.
set -euo pipefail
cd "$(dirname "$0")/.."
ID=$(cat extension/keys/extension-id)
HL="$PWD/build/hl"
[ -x "$HL" ] || { echo "Build first: ./scripts/build-app.sh"; exit 1; }
for DIR in "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts" \
           "$HOME/Library/Application Support/Google/Chrome Canary/NativeMessagingHosts"; do
  [ -d "$(dirname "$DIR")" ] || continue
  mkdir -p "$DIR"
  cat > "$DIR/app.highlightanything.host.json" <<JSON
{
  "name": "app.highlightanything.host",
  "description": "Highlight Anything: paints your highlights inside web pages",
  "path": "$HL",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$ID/"]
}
JSON
  echo "Registered in $DIR"
done
