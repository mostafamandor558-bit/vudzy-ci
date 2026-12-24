#!/bin/bash
# MX Player only: no private build, no token, no repository access.
# Runs in .github/workflows/mx-only.yml, whose job holds no secrets, because the APK comes from a
# third-party mirror and must never sit next to something that can read the private repo.
set -u
OUT=/tmp/ci
mkdir -p "$OUT/shots" "$OUT/ui"
FAILED_STEPS=0
source ci/mx-body.sh
run_mx_only mx
if [ "$FAILED_STEPS" -gt 0 ]; then
  echo "-- FAIL: $FAILED_STEPS stage(s) produced no usable evidence"
  exit 1
fi
echo "-- mx only: every stage ran"
