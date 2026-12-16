#!/bin/bash
# Use a real codesigning identity when one already exists. Never install a
# homemade root into System Certificate Trust Settings.
#   FRAMELOCK_IDENTITY="Developer ID Application: Your Name" ./build.sh
set -euo pipefail

if [[ -n "${FRAMELOCK_IDENTITY:-}" ]]; then
  echo "$FRAMELOCK_IDENTITY"
  exit 0
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
  security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}'
  exit 0
fi

exit 1
