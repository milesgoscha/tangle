#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_FILE="$ROOT_DIR/tangle/GoogleService-Info.plist"

if [[ -z "${GOOGLE_SERVICE_INFO_PLIST_BASE64:-}" ]]; then
  echo "GOOGLE_SERVICE_INFO_PLIST_BASE64 is not set; cannot generate GoogleService-Info.plist" >&2
  exit 1
fi

python3 <<'PY' "$TARGET_FILE"
import base64
import os
import pathlib
import sys

target_path = pathlib.Path(sys.argv[1])
raw_value = os.environ["GOOGLE_SERVICE_INFO_PLIST_BASE64"]
decoded = base64.b64decode(raw_value)
target_path.write_bytes(decoded)
PY

echo "Wrote ${TARGET_FILE}"
