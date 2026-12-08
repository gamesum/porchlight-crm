#!/usr/bin/env bash
# Runs the web app locally with hot reload and a working map:
#   bash tool/run_web.sh                # opens Chrome
#   bash tool/run_web.sh -d web-server  # just serves it; open http://localhost:8080
# Puts the key from web/maps.key into web/index.html for the run and puts the
# MAPS_WEB_KEY placeholder back afterwards, so the key never gets committed.
# If a run was killed before it could clean up (this happens on Windows), the next
# run, or `bash tool/run_web.sh --clean`, puts the placeholder back first.
# The key must allow the referrer http://localhost:8080/* (Cloud Console; SERVICES.md, Google Maps).
set -euo pipefail
cd "$(dirname "$0")/.."
# Whatever key is in the Maps script tag goes back to the placeholder.
restore() { sed -i -b -E 's#(maps/api/js\?key=)[^"&]*#\1MAPS_WEB_KEY#' web/index.html; }
restore
[ "${1:-}" = "--clean" ] && { echo "web/index.html has the placeholder."; exit 0; }
key=""
[ -f web/maps.key ] && key="$(tr -d '[:space:]' < web/maps.key)"
if [ -z "$key" ]; then
  echo "warning: no web/maps.key; the map will not load" >&2
else
  trap restore EXIT INT TERM
  sed -i -b -E "s#(maps/api/js\?key=)MAPS_WEB_KEY#\1${key}#" web/index.html
fi
device=(-d chrome)
[ "${1:-}" = "-d" ] && device=(-d "$2") && shift 2
flutter run "${device[@]}" --web-port 8080 "$@"
