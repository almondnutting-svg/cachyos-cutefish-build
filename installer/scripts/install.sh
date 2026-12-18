#!/usr/bin/env bash
# Compatibility entry point for users who invoke scripts/install.sh directly.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
exec "$SCRIPT_DIR/install.sh" "$@"
