#!/usr/bin/env bash
# Local-only installer regression: git is restricted to a disposable file fixture.
set -euo pipefail
repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export REAL_NODE REAL_GIT REAL_MV
REAL_NODE=$(command -v node)
REAL_GIT=$(command -v git)
REAL_MV=$(command -v mv)
mkdir -p "$tmp/bin" "$tmp/upstream" "$tmp/elsewhere"
git -C "$tmp/upstream" init -q
commit_index() {
  printf '%s\n' "$@" > "$tmp/upstream/index.html"
  git -C "$tmp/upstream" add index.html
  git -C "$tmp/upstream" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
  git -C "$tmp/upstream" rev-parse HEAD
}
good=$(commit_index before '// session.customWSS = true;' after)
missing=$(commit_index before after)
duplicate=$(commit_index '// session.customWSS = true;' '// session.customWSS = true;')

export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_COUNT=1
export GIT_CONFIG_KEY_0="url.file://$tmp/upstream.insteadOf"
export GIT_CONFIG_VALUE_0=https://github.com/steveseguin/vdo.ninja.git
cat > "$tmp/bin/npm" <<'SH'
#!/usr/bin/env bash
[[ "$*" == "ci --omit=dev" ]]
touch npm-called
SH
cat > "$tmp/bin/node" <<'SH'
#!/usr/bin/env bash
if [[ "${FAIL_REWRITE:-}" == 1 && "$1" == "-" ]]; then
  cat >/dev/null
  exit 42
fi
exec "$REAL_NODE" "$@"
SH
cat > "$tmp/bin/git" <<'SH'
#!/usr/bin/env bash
if [[ "${STOP_AFTER_CHECKOUT:-}" == 1 && "${3:-}" == checkout ]]; then
  "$REAL_GIT" "$@" || exit
  kill -TERM "$PPID"
  exit 0
fi
exec "$REAL_GIT" "$@"
SH
cat > "$tmp/bin/mv" <<'SH'
#!/usr/bin/env bash
if [[ -n "${RACE_DIR:-}" ]]; then
  touch "$RACE_DIR/$$"
  for ((tries=0; tries<500; tries++)); do
    contenders=("$RACE_DIR"/*)
    [[ "${#contenders[@]}" == 2 ]] && break
    sleep .01
  done
  [[ "${#contenders[@]}" == 2 ]] || exit 43
fi
exec "$REAL_MV" "$@"
SH
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
cd "$tmp/elsewhere"

prepare() {
  mkdir "$tmp/$1"
  cp "$repo/install.sh" "$tmp/$1/"
  printf '%s\n' "$2" > "$tmp/$1/vdoninja-version.txt"
}
run() {
  local name=$1
  shift
  bash "$tmp/$name/install.sh" "$@" > "$tmp/$name.log" 2>&1
}
assert_no_stage() {
  [[ -z "$(find "$tmp/$1" -maxdepth 1 -name '.site-stage.*' -print)" ]]
}
check_failure() {
  if run "$1" --website-only; then
    echo "Unexpected successful install: $1" >&2
    exit 1
  fi
  if grep -q 'Website ready' "$tmp/$1.log"; then return 1; fi
  [[ ! -e "$tmp/$1/site" && ! -L "$tmp/$1/site" ]]
  assert_no_stage "$1"
}
check_ready() {
  grep -q 'Website ready' "$tmp/$1.log"
  cmp "$tmp/expected" "$tmp/$1/site/index.html"
  [[ "$(git -C "$tmp/$1/site" rev-parse HEAD)" == "$good" ]]
  assert_no_stage "$1"
}
cat > "$tmp/expected" <<'HTML'
before
// offline_deployment: local HTTPS signaling
session.wss = "wss://" + window.location.host;
session.customWSS = false;
session.salt = "vdo.ninja";
session.configuration = {};
after
HTML

prepare normal "$good"
run normal
check_ready normal
[[ -f "$tmp/normal/npm-called" ]]
prepare website "$good"
run website --website-only
check_ready website
[[ ! -e "$tmp/website/npm-called" ]]
prepare missing "$missing"
check_failure missing
prepare duplicate "$duplicate"
check_failure duplicate
prepare fetch 0000000000000000000000000000000000000000
check_failure fetch
printf '%s\n' "$good" > "$tmp/fetch/vdoninja-version.txt"
run fetch --website-only
check_ready fetch
prepare rewrite "$good"
FAIL_REWRITE=1 check_failure rewrite
prepare stopped "$good"
STOP_AFTER_CHECKOUT=1 check_failure stopped

prepare existing "$good"
mkdir "$tmp/existing/site"
printf 'keep\n' > "$tmp/existing/site/index.html"
if run existing --website-only; then exit 1; fi
[[ "$(cat "$tmp/existing/site/index.html")" == keep ]]
prepare dangling "$good"
ln -s absent "$tmp/dangling/site"
if run dangling --website-only; then exit 1; fi
[[ "$(readlink "$tmp/dangling/site")" == absent ]]

prepare race "$good"
mkdir "$tmp/gate"
export RACE_DIR="$tmp/gate"
bash "$tmp/race/install.sh" --website-only > "$tmp/race-a.log" 2>&1 & first=$!
bash "$tmp/race/install.sh" --website-only > "$tmp/race-b.log" 2>&1 & second=$!
wins=0
if wait "$first"; then wins=$((wins + 1)); fi
if wait "$second"; then wins=$((wins + 1)); fi
[[ "$wins" == 1 ]]
[[ "$(grep -h 'Website ready' "$tmp/race-a.log" "$tmp/race-b.log" | wc -l)" == 1 ]]
cmp "$tmp/expected" "$tmp/race/site/index.html"
[[ ! -e "$tmp/race/site/site" ]]
assert_no_stage race
echo "10 local installer cases passed"
