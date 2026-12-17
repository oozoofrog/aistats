#!/bin/bash
# Publish the app and its update metadata together, then refresh the local broadcaster.
set -euo pipefail
tag="${1:?tag required}"
out="${2:?release directory required}"
notes="${3:?release notes file required}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
app="$out/Cydeck-${tag#v}-universal"
feed="$out/cydeck-update.json"
shasum -a 256 -c "$out/sha256.txt"
python3 - "$tag" "$feed" "$app.dmg" <<'PY'
import hashlib
import json
import pathlib
import sys

tag, feed, image = sys.argv[1:]
manifest = json.loads(pathlib.Path(feed).read_bytes())
asset, = manifest["assets"]
path = pathlib.Path(image)
if (manifest["tag_name"] != tag or manifest["draft"] or manifest["prerelease"]
        or asset["name"] != path.name or asset["size"] != path.stat().st_size
        or asset["digest"] != "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()):
    raise SystemExit("Release image and manifest do not match")
PY
gh release create "$tag" "$app.dmg" "$app.mcpb" "$feed" --verify-tag \
  --title "Cydeck $tag" --notes-file "$notes"
job="gui/$(id -u)/com.oozoofrog.cydeck.release-server"
if launchctl print "$job" >/dev/null 2>&1; then
  launchctl kill SIGUSR1 "$job"
fi
