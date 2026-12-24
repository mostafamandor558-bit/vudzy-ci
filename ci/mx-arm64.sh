#!/bin/bash
# MX Player on an arm64 image: the APK ships arm64-v8a only, so the only way it can render here is
# an arm64 Android image (no KVM on an x86_64 host, so this is slow and the attempt is capped).
# No secrets, no private build: the same token-free contract as mx-only.sh.
set -u
OUT=/tmp/ci
mkdir -p "$OUT/shots" "$OUT/ui"
FAILED_STEPS=0
CAP_MIN=${CAP_MIN:-40}

say() { echo; echo "===== $* ====="; }

say "arm64 attempt: waiting for a booted device"
start=$(date +%s)
booted=""
while :; do
  now=$(date +%s)
  if [ $(( (now - start) / 60 )) -ge "$CAP_MIN" ]; then break; fi
  if [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then booted=1; break; fi
  sleep 20
done
if [ -z "$booted" ]; then
  echo "-- NOT MEASURED: the arm64 image did not finish booting within ${CAP_MIN} minutes on an x86_64 host"
  echo "-- (an arm64 system image runs without KVM here, so this is the expected cost, not an MX failure)"
  exit 1
fi
echo "-- booted after $(( ($(date +%s) - start) / 60 )) minutes"
echo "-- abi: $(adb shell getprop ro.product.cpu.abi | tr -d '\r') / $(adb shell getprop ro.product.cpu.abilist | tr -d '\r')"
echo "-- screen: $(adb shell wm size | tr -d '\r') / $(adb shell wm density | tr -d '\r')"

source ci/mx-body.sh
# No locale change on this image: a framework restart on a TCG-emulated arm64 device can cost the
# whole attempt, and the question here is whether MX renders at all.
mx_locale() { echo "-- locale change skipped on the arm64 image: the question here is whether MX renders at all"; }
run_mx_only mx-arm64
if [ "$FAILED_STEPS" -gt 0 ]; then
  echo "-- FAIL: $FAILED_STEPS stage(s) produced no usable evidence"
  exit 1
fi
echo "-- arm64 attempt: every stage ran"
