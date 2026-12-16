"""Package the signed Universal CLI and check the advertised MCP tool count."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile


root = Path(__file__).resolve().parents[1]
if len(sys.argv) != 3:
    sys.exit("Usage: package-mcpb.py <signed Cydeck.app> <output directory>")
cli = Path(sys.argv[1]).resolve() / "Contents/MacOS/cydeck"
output = Path(sys.argv[2]).resolve()
registry = json.loads((root / "server.json").read_text())
version = registry["version"]
requirement = ('anchor apple generic and identifier "com.oozoofrog.cydeck.cli" '
               'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
subprocess.run(["codesign", "--verify", "--strict", "-R=" + requirement, cli], check=True)
if set(subprocess.check_output(["lipo", "-archs", cli], text=True).split()) != {"arm64", "x86_64"}:
    sys.exit("Expected a Universal CLI")

requests = [
    {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18",
     "capabilities": {}, "clientInfo": {"name": "cydeck-package", "version": version}}},
    {"method": "notifications/initialized"},
    {"id": 2, "method": "tools/list", "params": {}},
]
with tempfile.TemporaryDirectory() as home:
    lines = subprocess.check_output(
        [cli, "mcp"], timeout=20, text=True, env={**os.environ, "CYDECK_HOME": home},
        input="".join(json.dumps({"jsonrpc": "2.0", **r}) + "\n" for r in requests),
    )
results = {r["id"]: r["result"] for r in map(json.loads, lines.splitlines())}
if results[1]["serverInfo"]["version"] != version:
    sys.exit("Signed CLI version does not match server.json")
tools = results[2]["tools"]
advertised = re.findall(r"\b(\d+) MCP tools\b", (root / "docs/index.html").read_text())
if advertised != [str(len(tools))]:
    sys.exit(f"Expected the landing page to advertise {len(tools)} MCP tools")

manifest = {
    "manifest_version": "0.3",
    "name": "cydeck",
    "display_name": "Cydeck",
    "version": version,
    "description": registry["description"],
    "long_description": "Runs locally on macOS 14 or later. Your MCP client can read system "
                        "metrics and information about your processes. History requires the "
                        "separate Cydeck menu bar app. Skip this extension if already connected.",
    "author": {"name": "oozoofrog"},
    "homepage": "https://oozoofrog.dev/cydeck/",
    "license": "MIT",
    "icon": "icon.png",
    "compatibility": {"platforms": ["darwin"]},
    "server": {"type": "binary", "entry_point": "server/cydeck",
               "mcp_config": {"command": "${__dirname}/server/cydeck", "args": ["mcp"]}},
    "tools": [{"name": tool["name"], "description": tool["description"]} for tool in tools],
}
output.mkdir(parents=True, exist_ok=True)
bundle = output / f"Cydeck-{version}-universal.mcpb"
with tempfile.TemporaryDirectory(dir=output) as work:
    staged = Path(work) / bundle.name
    with zipfile.ZipFile(staged, "w") as archive:
        for name, data in [("manifest.json", json.dumps(manifest, indent=2).encode()),
                           ("icon.png", (root / "Resources/AppIcon.png").read_bytes()),
                           ("LICENSE", (root / "LICENSE").read_bytes()),
                           ("server/cydeck", cli.read_bytes())]:
            info = zipfile.ZipInfo(name)
            info.external_attr = (0o100755 if name == "server/cydeck" else 0o100644) << 16
            archive.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED)
    staged.replace(bundle)
print(f"{bundle} ({len(tools)} tools)")
