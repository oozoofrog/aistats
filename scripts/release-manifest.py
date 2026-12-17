#!/usr/bin/env python3
"""Produce the small public update feed from the final, stapled DMG."""
import hashlib
import json
import re
import sys
from pathlib import Path


def manifest(image):
    match = re.fullmatch(r"Cydeck-((?:0|[1-9]\d{0,3})(?:\.(?:0|[1-9]\d{0,3})){2})-universal\.dmg",
                         image.name, re.ASCII)
    if not match or not 0 < image.stat().st_size <= 256_000_000:
        raise ValueError("Expected a versioned Cydeck universal disk image")
    tag = "v" + match.group(1)
    sha = hashlib.sha256()
    with image.open("rb") as src:
        for chunk in iter(lambda: src.read(1024 * 1024), b""):
            sha.update(chunk)
    return {"tag_name": tag, "draft": False, "prerelease": False, "assets": [{
        "name": image.name, "size": image.stat().st_size, "digest": "sha256:" + sha.hexdigest(),
        "browser_download_url": f"https://github.com/oozoofrog/cydeck/releases/download/{tag}/{image.name}",
    }]}


if __name__ == "__main__":
    dmg = Path(sys.argv[1])
    dmg.with_name("cydeck-update.json").write_text(json.dumps(manifest(dmg), separators=(",", ":")) + "\n")
