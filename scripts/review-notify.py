"""Emit the RemoteDebug notify object for this Cydeck Paseo session."""

import json
import os
from pathlib import Path
import subprocess
import sys

agent = os.getenv("PASEO_AGENT_ID")
if not agent:
    sys.exit("No Paseo session in this shell.")
home = os.getenv("PASEO_HOME") or str(Path.home() / ".paseo")
session = json.loads(subprocess.check_output([
    os.getenv("PASEO_CLI") or "paseo", "inspect", agent, "--home", home, "--json",
], timeout=10))
if (session["Id"] != agent or session["Archived"]
        or Path(session["Cwd"]).resolve() != Path(__file__).resolve().parents[1]):
    sys.exit("The Paseo session does not match this Cydeck workspace.")

print(json.dumps({"kind": "paseo", "agent_id": agent, "home": home,
                  "behavior": "queue", "on_hold": True}))
