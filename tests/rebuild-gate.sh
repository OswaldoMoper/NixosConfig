#!/usr/bin/env bash
# Runs the rebuild gate against fake nix, nixos-rebuild, getent and readlink and
# fake guards, and checks, for each nixos-rebuild mode, what it ran and how it
# exited.
#
#   bash tests/rebuild-gate.sh scripts/rebuild-gate.sh
set -euo pipefail

gate_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin" "$work/home"
bash_path="$(command -v bash)"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# Each fake logs one line to $CALLS.
fake nix <<'EOF'
echo "nix $*" >> "$CALLS"
case "$1" in
  flake) exit 0 ;;
  build) echo "$BUILT" ;;
  *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
esac
EOF
fake nixos-rebuild <<'EOF'
echo "nixos-rebuild $*" >> "$CALLS"
exit "${FAKE_REBUILD_RC:-0}"
EOF
fake getent <<'EOF'
[ "$*" = "passwd tester" ] || { echo "fake getent: unexpected $*" >&2; exit 2; }
echo "tester:x:1000:100::$HOME:/bin/sh"
EOF
fake readlink <<'EOF'
echo "readlink $*" >> "$CALLS"
[ "$*" = "-f /run/current-system" ] || { echo "fake readlink: unexpected $*" >&2; exit 1; }
echo "${FAKE_LIVE:-$BUILT}"
EOF
for g in fresh caches pre access verify; do
  fake "guard-$g" <<EOF
echo "guard $g \$*" >> "\$CALLS"
exit "\${FAKE_${g^^}_RC:-0}"
EOF
done

for p in nix nixos-rebuild getent readlink; do
  [ "$(PATH="$bin:$PATH" command -v "$p")" = "$bin/$p" ] || { echo "$p does not resolve to the fake" >&2; exit 1; }
done

built=/nix/store/00000000000000000000000000000000-nixos-system-web
base=(
  GATE_FLAKE=. GATE_HOST=web
  GATE_FRESH="$bin/guard-fresh" GATE_CACHES="$bin/guard-caches"
  GATE_PRE_DEPLOY="$bin/guard-pre" GATE_ACCESS="$bin/guard-access" GATE_VERIFY="$bin/guard-verify"
  SUDO_USER=tester
)

cases=0 failures=0 name="" problems="" out="" rc=0
calls="$work/calls"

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

# run NAME [VAR=value ...] -- [gate args ...]: one gate run, judged by the
# assertions after it.
run() {
  finish
  name="$1" problems="" rc=0
  shift
  local vars=()
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    vars+=("$1")
    shift
  done
  [ "$#" -eq 0 ] || shift
  : > "$calls"
  out="$(cd "$work" && env -i PATH="$bin:$PATH" HOME="$work/home" XDG_CONFIG_HOME="$work/home/.config" \
    TMPDIR="$work" CALLS="$calls" BUILT="$built" "${base[@]}" "${vars[@]}" \
    bash -euo pipefail "$gate_sh" "$@" 2>&1)" || rc=$?
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, expected $1"; }
called() { grep -qE -- "$1" "$calls" || bad "never ran: $1"; }
not_called() { ! grep -qE -- "$1" "$calls" || bad "ran: $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
# The log is exactly these patterns, one line each, in this order.
ran_exactly() {
  local got
  got="$(wc -l < "$calls")"
  [ "$got" -eq "$#" ] || bad "ran $got commands, expected $#"
  local i=0 pat line
  for pat; do
    i=$((i + 1))
    line="$(sed -n "${i}p" "$calls")"
    grep -qE -- "$pat" <<< "$line" || bad "command $i is '$line', expected $pat"
  done
}

# What every mode runs before nixos-rebuild.
guards=(
  '^guard fresh $'
  '^guard caches $'
  '^nix flake check \.$'
  '^guard pre $'
  '^nix build --no-link --print-out-paths \.#nixosConfigurations\.web\.config\.system\.build\.toplevel$'
  "^guard access $built\$"
)

# switch
run "switch runs the guards, nixos-rebuild switch with the extra args, and verifies" -- switch --show-trace
exits 0
ran_exactly "${guards[@]}" '^nixos-rebuild switch --flake \.#web --show-trace$' \
  '^readlink -f /run/current-system$' '^guard verify $'
says "rebuild gate passed for web"
run "no mode argument means switch"
exits 0
ran_exactly "${guards[@]}" '^nixos-rebuild switch --flake \.#web$' \
  '^readlink -f /run/current-system$' '^guard verify $'
run "a leading flag means switch, and the flag reaches nixos-rebuild" -- --show-trace
exits 0
called '^nixos-rebuild switch --flake \.#web --show-trace$'; called '^guard verify $'
run "switch on a machine not running the build exits 1 without verifying" FAKE_LIVE=/nix/store/other -- switch
exits 1; not_called '^guard verify'
says "this machine is NOT running what we built"
run "switch that does not verify clean exits 1" FAKE_VERIFY_RC=1 -- switch
exits 1; called '^guard verify $'
run "switch where nixos-rebuild exits 4 but the build runs and verifies passes with a warning" FAKE_REBUILD_RC=4 -- switch
exits 0; called '^guard verify $'
says "nixos-rebuild exited 4, but this machine runs the closure we built"

# test
run "test runs the guards, nixos-rebuild test, and verifies" -- test
exits 0
ran_exactly "${guards[@]}" '^nixos-rebuild test --flake \.#web$' \
  '^readlink -f /run/current-system$' '^guard verify $'
says "rebuild gate passed for web"
run "test on a machine not running the build exits 1 without verifying" FAKE_LIVE=/nix/store/other -- test
exits 1; not_called '^guard verify'
says "this machine is NOT running what we built"
run "test that does not verify clean exits 1" FAKE_VERIFY_RC=1 -- test
exits 1; called '^guard verify $'
run "test where nixos-rebuild exits 4 but the build runs and verifies passes with a warning" FAKE_REBUILD_RC=4 -- test
exits 0; called '^guard verify $'
says "nixos-rebuild exited 4, but this machine runs the closure we built"

# boot
run "boot runs the guards and nixos-rebuild boot, and neither reads the live system nor verifies" -- boot
exits 0
ran_exactly "${guards[@]}" '^nixos-rebuild boot --flake \.#web$'
says "boot staged $built for the next start"
run "boot exits with the code nixos-rebuild exited with" FAKE_REBUILD_RC=3 -- boot
exits 3; not_called '^guard verify'
says "nixos-rebuild exited 3"

# dry-activate
run "dry-activate runs the guards and nixos-rebuild dry-activate, and verifies nothing" -- dry-activate
exits 0
ran_exactly "${guards[@]}" '^nixos-rebuild dry-activate --flake \.#web$'
says "dry-activate changed nothing"
run "dry-activate exits with the code nixos-rebuild exited with" FAKE_REBUILD_RC=3 -- dry-activate
exits 3; not_called '^guard verify'

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
