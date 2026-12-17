#!/usr/bin/env bash
# Runs the cache guard with a fake nix that reports the substituters and
# trusted-users set here, and a fake id for the user asking. The runs with a
# terminal go through script(1), which gives the guard a pty and types the answer.
#
#   bash tests/cache-guard.sh scripts/cache-guard.sh
set -euo pipefail

guard_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin"
bash_path="$(command -v bash)"
conf="$work/home/.config/nix/nix.conf"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# Substituters are $WORK/active plus whatever extra-substituters the user's
# nix.conf adds, so a written nix.conf shows up the way it would in real Nix.
fake nix <<'EOF'
case "$*" in
  'config show substituters')
    extra=""
    if [ -f "$WORK/home/.config/nix/nix.conf" ]; then
      extra="$(sed -n 's/^extra-substituters = //p' "$WORK/home/.config/nix/nix.conf")"
    fi
    echo "$(cat "$WORK/active") $extra"
    ;;
  'config show trusted-users') cat "$WORK/trusted" ;;
  *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
esac
EOF

fake id <<'EOF'
case "$*" in
  -u) echo 1000 ;;
  -un) echo tester ;;
  -nG) echo users ;;
  *) echo "fake id: unexpected $*" >&2; exit 1 ;;
esac
EOF

for p in nix id; do
  [ "$(PATH="$bin:$PATH" command -v "$p")" = "$bin/$p" ] || { echo "$p does not resolve to the fake" >&2; exit 1; }
done
command -v script > /dev/null || { echo "script (util-linux) is not on PATH" >&2; exit 1; }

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

# start NAME TRUSTED: a fresh home with no nix.conf, cache.nixos.org already
# active, and TRUSTED as the trusted-users Nix reports.
start() {
  finish
  name="$1" problems="" rc=0
  rm -rf "${work:?}/home"
  mkdir -p "$work/home"
  echo 'https://cache.nixos.org' > "$work/active"
  echo "$2" > "$work/trusted"
}

# The variables the deploy wrapper exports; SHELL is what script(1) runs -c with.
guard_env=(env -i PATH="$bin:$PATH" HOME="$work/home" WORK="$work" SHELL="$bash_path"
  CACHE_SUBSTITUTERS='https://cache.nixos.org/ https://cache.example'
  CACHE_KEYS='cache.example-1:KEY')

# run_no_tty: the guard with stdin from /dev/null, under -euo pipefail like
# writeShellApplication builds.
run_no_tty() {
  out="$("${guard_env[@]}" bash -euo pipefail "$guard_sh" < /dev/null 2>&1)" || rc=$?
}

# run_tty ANSWER: the guard on a pty, answering ANSWER to its prompt.
run_tty() {
  out="$(printf '%s\n' "$1" | "${guard_env[@]}" \
    script -qec "bash -euo pipefail $(printf '%q' "$guard_sh")" /dev/null 2>&1)" || rc=$?
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, not $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
not_says() { ! grep -qF -- "$1" <<< "$out" || bad "said: $1"; }
no_conf() { [ ! -e "$conf" ] || bad "wrote $conf"; }

start "with no terminal it lists the missing cache, prints the fix and exits 0 without writing nix.conf" tester
run_no_tty
exits 0
says 'cache-guard: your Nix configuration is missing 1 cache(s) this build needs'
says '  https://cache.example'
not_says '  https://cache.nixos.org'
says '  No terminal to ask, so carrying on without them.'
says '    extra-substituters = https://cache.example'
says '    extra-trusted-public-keys = cache.example-1:KEY'
not_says 'choice'
no_conf

start "a trusted user answering c gets the cache merged into nix.conf and continues" tester
mkdir -p "$(dirname "$conf")"
echo 'extra-substituters = https://old.example' > "$conf"
run_tty c
exits 0
says 'choice [c/s/a]:'
says "  wrote $conf (previous contents kept as $conf.cache-guard-backup)"
says '  caches are active now'
[ "$(cat "$conf")" = $'extra-substituters = https://old.example https://cache.example\nextra-trusted-public-keys = cache.example-1:KEY' ] \
  || bad "nix.conf is: $(cat "$conf")"
[ "$(cat "$conf.cache-guard-backup")" = 'extra-substituters = https://old.example' ] \
  || bad "backup is: $(cat "$conf.cache-guard-backup")"

start "a trusted user answering s carries on without the cache and writes nothing" tester
run_tty s
exits 0; says 'choice [c/s/a]:'; says '  carrying on without them'; no_conf

start "a trusted user answering a aborts with exit 1 and writes nothing" tester
run_tty a
exits 1; says 'choice [c/s/a]:'; says '  aborted, nothing was deployed'; no_conf

start "a user outside trusted-users answering s is told to ask root and carries on" root
run_tty s
exits 0
says '  You are not in trusted-users, so Nix would ignore any cache you add'
says 'choice [s/a]:'; not_says '[c]'
says '  carrying on without them'; no_conf

start "a user outside trusted-users answering a aborts with exit 1" root
run_tty a
exits 1; says 'choice [s/a]:'; says '  aborted, nothing was deployed'; no_conf

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
