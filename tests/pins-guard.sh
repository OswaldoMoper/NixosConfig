#!/usr/bin/env bash
# Runs the pins guard against a fake ssh, which answers the revision the box
# runs, and a git repository whose committed flake.lock is what that revision
# has and whose working flake.lock is what is about to be deployed.
#
#   bash tests/pins-guard.sh scripts/pins-guard.sh
set -euo pipefail

pins_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
flake="$work/flake"
mkdir -p "$bin" "$flake"
bash_path="$(command -v bash)"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# $WORK/rev holds the revision the box answers; $WORK/down makes it unreachable.
fake ssh <<'EOF'
if [ -e "$WORK/down" ]; then
  echo 'ssh: connect to host box port 22: Connection refused' >&2
  exit 255
fi
cat "$WORK/rev"
EOF

[ "$(PATH="$bin:$PATH" command -v ssh)" = "$bin/ssh" ] || { echo "ssh does not resolve to the fake" >&2; exit 1; }

export HOME="$work" GIT_CONFIG_NOSYSTEM=1
git -C "$flake" init -q
git -C "$flake" config user.name test
git -C "$flake" config user.email test@example.invalid

# lock NIXPKGS APP: a flake.lock whose root has the inputs nixpkgs and app,
# locked at those revisions.
lock() {
  printf '{"nodes":{"root":{"inputs":{"nixpkgs":"nixpkgs","app":"app"}},'
  printf '"nixpkgs":{"locked":{"rev":"%s"}},"app":{"locked":{"rev":"%s"}}},' "$1" "$2"
  printf '"root":"root","version":7}\n'
}

cases=0 failures=0 name="" problems="" out="" rc=0

finish() {
  [ -n "$name" ] || return 0
  cases=$((cases + 1))
  if [ -z "$problems" ]; then
    echo "ok    $name"
  else
    failures=$((failures + 1))
    printf 'FAIL  %s%s\n' "$name" "$problems"
    printf '%s\n' "$out" | tail -n 12 | sed 's/^/      | /'
  fi
  name=""
}

# run NAME "DEPLOYED" "CURRENT": commits DEPLOYED as the lock the
# box runs, leaves CURRENT in the working tree, and runs the guard for the node
# "node" on "box" with app as its only application input, under -euo pipefail
# like the wrapper writeShellApplication builds.
run() {
  finish
  name="$1" problems="" rc=0
  printf '%s' "$2" > "$flake/flake.lock"
  git -C "$flake" add flake.lock
  git -C "$flake" commit -q --allow-empty -m deployed
  git -C "$flake" rev-parse HEAD > "$work/rev"
  printf '%s' "$3" > "$flake/flake.lock"
  out="$(env -i PATH="$bin:$PATH" HOME="$work" GIT_CONFIG_NOSYSTEM=1 WORK="$work" \
    PINS_FLAKE="$flake" PINS_HOST=box PINS_SSH_USER=deployer PINS_NODE=node PINS_APPS=app \
    bash -euo pipefail "$pins_sh" 2>&1)" || rc=$?
  rm -f "$work/down"
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, not $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
not_says() { ! grep -qF -- "$1" <<< "$out" || bad "said: $1"; }

run "no pin moved: exits 0 and names the revision it compared against" "$(lock n1 a1)" "$(lock n1 a1)"
exits 0; says "pins: compared against $(cat "$work/rev"), the revision box runs"; not_says 'moves'

run "a moved pin that is not an application input is reported and passes" "$(lock n1 a1)" "$(lock n2 a1)"
exits 0; says 'pins: nixpkgs moves n1 -> n2'; says 'pins: compared against'; not_says 'app moves'

run "a moved application input that GATE_PIN_OK does not name exits 1" "$(lock n1 a1)" "$(lock n1 a2)"
exits 1
says 'pins: application input app moves a1 -> a2, and GATE_PIN_OK does not name it'
says "  GATE_PIN_OK='<input> ...' deploy-node"
says "If it is not, put the pin back to what $(cat "$work/rev") has before deploying."
not_says 'pins: compared against'

touch "$work/down"
run "a box that does not answer exits 2 rather than reading as nothing moved" "$(lock n1 a1)" "$(lock n1 a2)"
exits 2
says 'pins: box did not say which revision it runs (unreachable, or deployed from a'
says 'dirty tree, which records none), so what moved since then is unknown'
not_says 'moves'

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
