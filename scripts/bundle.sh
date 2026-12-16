#!/bin/bash
# Keep the documented shell entry point for existing installs.
set -euo pipefail
cd "$(dirname "$0")/.."
exec /usr/bin/env swift scripts/bundle.swift "$@"
