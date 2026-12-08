#!/usr/bin/env bash
# Points this copy of Porchlight at your Firebase project:
#   ./tool/setup.sh <your-firebase-project-id>
# Replaces the placeholder project ID everywhere it appears. Run it once.
set -euo pipefail
id="${1:-}"
if [[ ! "$id" =~ ^[a-z][a-z0-9-]{4,29}$ ]]; then
  echo "usage: ./tool/setup.sh <firebase-project-id>   (lowercase letters, digits, dashes)" >&2
  exit 64
fi
cd "$(dirname "$0")/.."
files=$(grep -rl --exclude-dir={.git,node_modules,build,.dart_tool} --exclude=setup.sh 'your-project-id' . || true)
if [ -z "$files" ]; then
  echo "Nothing to change: the project ID is already set."
  exit 0
fi
for f in $files; do
  sed -i.bak "s/your-project-id/$id/g" "$f" && rm -f "$f.bak"
  echo "  $f"
done
printf '{\n  "projects": { "default": "%s" }\n}\n' "$id" > .firebaserc
echo "Done. Next: flutterfire configure --project $id (see SETUP.md)."
