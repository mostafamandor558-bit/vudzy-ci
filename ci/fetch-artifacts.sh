#!/usr/bin/env bash
# Fetch the test build the publisher uploaded as a GitHub Actions artifact.
#
# Nothing here touches git: the APK lives in Actions artifact storage, is not anonymously reachable,
# and is downloaded inside the run with the workflow's own token. The manifest then names it as
#   local:/tmp/ci/artifacts/<file>
# so every existing check keeps working unchanged, and no build ever enters a commit again.
#
# Settings come from ci/artifact-source.txt (key=value, one per line):
#   repo=owner/name     the repository whose Actions storage holds the artifact (default: this one)
#   name=test-build     the artifact name the publisher uploads
#   match=*.apk         optional: which file inside the artifact to keep (default: every file)
#   out=/tmp/ci/artifacts
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cfg="$here/artifact-source.txt"

repo=""; name=""; match=""; out="/tmp/ci/artifacts"
if [ -f "$cfg" ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      repo)  repo=${v//[[:space:]]/} ;;
      name)  name=$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//') ;;
      match) match=$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//') ;;
      out)   out=$(printf '%s' "$v" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//') ;;
    esac
  done < "$cfg"
fi
[ -n "$repo" ] || repo="${GITHUB_REPOSITORY:-}"
[ -n "$name" ] || { echo "-- FAIL: ci/artifact-source.txt names no artifact (name=)"; exit 1; }
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set, so the artifact cannot be fetched}"
out=${out:-/tmp/ci/artifacts}
mkdir -p "$out"

echo "-- looking for the artifact «$name» in $repo"
api="https://api.github.com/repos/$repo/actions/artifacts?per_page=100"
json=$(curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" -H 'Accept: application/vnd.github+json' "$api") \
  || { echo "-- FAIL: the artifact list could not be read from $repo"; exit 1; }

id=$(ARTJSON="$json" ARTNAME="$name" python3 - <<'PY'
import json, os
name = os.environ["ARTNAME"]
try:
    data = json.loads(os.environ["ARTJSON"])
except Exception:
    raise SystemExit(0)
arts = [a for a in data.get("artifacts", []) if not a.get("expired")]
arts.sort(key=lambda a: a.get("created_at", ""), reverse=True)
for a in arts:
    if a.get("name") == name:
        print(a["id"]); break
PY
)
if [ -z "$id" ]; then
  echo "-- FAIL: no unexpired artifact named «$name» in $repo"
  printf '%s' "$json" | ARTNAME="$name" python3 -c 'import json,os,sys
d=json.load(sys.stdin)
for a in d.get("artifacts",[])[:10]: print("   available:", a.get("name"), a.get("created_at"), "expired" if a.get("expired") else "")' || true
  exit 1
fi
echo "-- artifact id $id; downloading it into $out"

zip=/tmp/ci/artifact.zip
rm -f "$zip"
curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" -H 'Accept: application/vnd.github+json' \
  -o "$zip" "https://api.github.com/repos/$repo/actions/artifacts/$id/zip" \
  || { echo "-- FAIL: the artifact zip could not be downloaded"; exit 1; }

mkdir -p "$out"
unzip -o -q "$zip" -d "$out" || { echo "-- FAIL: the artifact zip could not be unpacked"; exit 1; }
if [ -n "$match" ]; then
  find "$out" -type f ! -name "$match" -delete 2>/dev/null || true
fi

echo '-- what arrived:'
find "$out" -type f -printf '-- %s bytes  %p\n' | sort
if [ -z "$(find "$out" -type f -print -quit)" ]; then
  echo '-- FAIL: the artifact unpacked to nothing'
  exit 1
fi
find "$out" -type f -exec sha256sum {} \; | sed 's/^/-- sha256 /'
