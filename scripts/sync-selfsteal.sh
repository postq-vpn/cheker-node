#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="$root/tools/selfsteal"
ref="${1:-main}"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
git clone --quiet --filter=blob:none --no-checkout https://github.com/DigneZzZ/remnawave-scripts.git "$tmp/repo"
git -C "$tmp/repo" fetch --quiet origin "$ref"
sha=$(git -C "$tmp/repo" rev-parse FETCH_HEAD)
mkdir -p "$tmp/stage/upstream"
for f in selfsteal.sh LICENSE; do
    git -C "$tmp/repo" show "$sha:$f" > "$tmp/stage/upstream/$f"
done
blob=$(git -C "$tmp/repo" rev-parse "$sha:selfsteal.sh")
version=$(sed -n 's/^SCRIPT_VERSION="\([^"]*\)"/\1/p' "$tmp/stage/upstream/selfsteal.sh")
python3 - "$sha" "$blob" "$version" "$tmp/stage/upstream.lock" <<'PY'
import json, sys
sha, blob, version, path = sys.argv[1:]
with open(path, "w") as f:
    json.dump(dict(repository="https://github.com/DigneZzZ/remnawave-scripts", commit=sha, script_git_blob=blob, version=version), f, indent=2)
    f.write("\n")
PY
python3 "$dest/adapt.py" "$tmp/stage" > "$tmp/adapted.sh"
bash -n "$tmp/stage/upstream/selfsteal.sh"
bash -n "$tmp/adapted.sh"
bash -n "$root/modules/security/selfsteal.sh"
cp "$tmp/stage/upstream/"* "$dest/upstream/"
cp "$tmp/stage/upstream.lock" "$dest/upstream.lock"
install -m 0755 "$tmp/adapted.sh" "$dest/selfsteal.sh"
git -C "$root" diff --stat -- tools/selfsteal
echo "Imported $sha ($version). Review git diff and test before committing."
