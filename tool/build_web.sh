#!/usr/bin/env bash
# Builds the web app into hosting/app, served at https://your-project-id.web.app/app/
#   bash tool/build_web.sh && firebase deploy --only hosting
# The Maps JavaScript key goes in web/maps.key (untracked, one line).
set -euo pipefail
cd "$(dirname "$0")/.."
flutter build web --release --base-href /app/
key=""
[ -f web/maps.key ] && key="$(tr -d '[:space:]' < web/maps.key)"
[ -z "$key" ] && echo "warning: no web/maps.key; the map will not load on the web" >&2
sed -i.bak "s/MAPS_WEB_KEY/${key}/" build/web/index.html && rm build/web/index.html.bak
rm -rf hosting/app
cp -r build/web hosting/app
echo "Built hosting/app"
