#!/usr/bin/env bash
# Home Inventory installer: the one public entry point.
#
#   curl -fsSL https://releases.dsdar.com/install.sh | sudo bash
#   curl -fsSL https://releases.dsdar.com/install.sh | sudo bash -s -- --channel beta
#
# Picks an infrastructure release from a channel, verifies its bootstrap script
# against the release manifest, and runs it. Any other options are passed to
# bootstrap.sh. Kept small and backward compatible: it is shared by all releases.
set -euo pipefail

DIST_URL="${INVENTORY_DIST_URL:-https://releases.dsdar.com}"
CHANNEL="stable"
VERSION=""
BOOTSTRAP_ARGS=()

die() { printf '[install] ERROR: %s\n' "$*" >&2; exit 1; }

# Retry downloads: right after boot the network can be up before name lookups work.
fetch() { curl -fsSL --connect-timeout 15 --retry 5 --retry-delay 5 --retry-all-errors "$@"; }

# Where the Services release's files are (phase 2, issue dsdarhq/Inventory#1): the folder of the channel's
# manifest_url, so a second product's channel (releases.dsdar.com/management/) can name the shared Services at
# releases.dsdar.com/infra/. Only on the channel's own site and only an infra/<version>/ folder; otherwise, and for
# any version but the channel's latest, <dist url>/infra/<version> as before.
infra_base() {  # channel.json, version
  python3 - "$1" "$2" "$DIST_URL" <<'PY'
import json, sys, urllib.parse
channel_path, version, dist_url = sys.argv[1:]
try:
    entry = json.load(open(channel_path)).get("infrastructure") or {}
except (OSError, ValueError):
    entry = {}
url = entry.get("manifest_url") or "" if entry.get("latest") == version else ""
want, got = urllib.parse.urlsplit(dist_url), urllib.parse.urlsplit(url)
suffix = f"/infra/{version}/manifest.json"
if ((got.scheme, got.netloc) == (want.scheme, want.netloc) and got.scheme in ("https", "http")
        and got.path.endswith(suffix) and not got.query and not got.fragment and ".." not in got.path.split("/")):
    print(f"{got.scheme}://{got.netloc}{got.path[:-len('/manifest.json')]}")
else:
    print(f"{dist_url.rstrip('/')}/infra/{version}")
PY
}

while [ $# -gt 0 ]; do
  case "$1" in
    --channel)  CHANNEL="${2:?}"; shift 2 ;;
    --version)  VERSION="${2:?}"; shift 2 ;;
    --dist-url) DIST_URL="${2:?}"; shift 2 ;;
    *)          BOOTSTRAP_ARGS+=("$1"); shift ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "run as root: curl ... | sudo bash"
command -v curl >/dev/null || die "curl is required"
command -v python3 >/dev/null || die "python3 is required (included in Raspberry Pi OS)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fetch "${DIST_URL}/channel-${CHANNEL}.json" -o "$tmp/channel.json" \
  || die "channel '${CHANNEL}' not found at ${DIST_URL} (no release published yet?)"

latest="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["infrastructure"]["latest"])' "$tmp/channel.json")"
VERSION="${VERSION:-$latest}"
printf '[install] channel %s, infrastructure %s\n' "$CHANNEL" "$VERSION"

base="$(infra_base "$tmp/channel.json" "$VERSION")"
fetch "${base}/manifest.json" -o "$tmp/manifest.json" || die "release ${VERSION} not found"
fetch "${base}/bootstrap.sh" -o "$tmp/bootstrap.sh" || die "bootstrap for ${VERSION} not found"

python3 - "$tmp/channel.json" "$tmp/manifest.json" "$tmp/bootstrap.sh" "$VERSION" "$latest" <<'PY'
import hashlib, json, sys
channel_path, manifest_path, bootstrap_path, version, latest = sys.argv[1:]
def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()
if version == latest:
    expected = json.load(open(channel_path))["infrastructure"]["manifest_sha256"]
    if sha(manifest_path) != expected:
        sys.exit("[install] ERROR: manifest checksum does not match the channel index")
m = json.load(open(manifest_path))
boot = next(c for c in m["components"] if c["name"] == "bootstrap")
if sha(bootstrap_path) != boot["sha256"]:
    sys.exit("[install] ERROR: bootstrap checksum does not match the manifest")
print("[install] bootstrap verified")
PY

exec bash "$tmp/bootstrap.sh" --version "$VERSION" --channel "$CHANNEL" --dist-url "$DIST_URL" "${BOOTSTRAP_ARGS[@]}"
