#!/usr/bin/env bash
# Runs the freshness guard against a checkout of a bare repository built here,
# which stands in for the remote, so fetching never leaves this directory.
#
#   bash tests/freshness-guard.sh scripts/freshness-guard.sh
set -euo pipefail

guard_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
origin="$work/origin.git"
flake="$work/flake"
other="$work/other"

export HOME="$work" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main

git init -q --bare "$origin"
git clone -q "$origin" "$other" 2>/dev/null
echo one > "$other/file"
git -C "$other" add file
git -C "$other" commit -q -m one
git -C "$other" push -q origin main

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

# start NAME: a fresh clone of the remote as the checkout to deploy.
start() {
  finish
  name="$1" problems="" rc=0
  rm -rf "$flake"
  git clone -q "$origin" "$flake"
}

# run [DIR]: runs the guard on DIR (the checkout by default) with the variables
# the deploy wrapper exports, under -euo pipefail like writeShellApplication builds.
run() {
  out="$(env -i PATH="$PATH" HOME="$work" GIT_CONFIG_NOSYSTEM=1 \
    FRESH_FLAKE="${1:-$flake}" FRESH_NODE=node \
    bash -euo pipefail "$guard_sh" 2>&1)" || rc=$?
}

# remote_commit MSG: a commit the remote has and the checkout has not fetched.
remote_commit() {
  echo "$1" >> "$other/file"
  git -C "$other" commit -q -am "$1"
  git -C "$other" push -q origin main
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, not $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
quiet() { [ -z "$out" ] || bad "said something: $(head -n 1 <<< "$out")"; }

start "a directory that is not a git checkout exits 0 and says freshness cannot be checked"
mkdir -p "$work/plain"
run "$work/plain"
exits 0; says "fresh: $work/plain is not a git checkout, so freshness cannot be checked"

start "a branch with no upstream exits 0 and says freshness cannot be checked"
git -C "$flake" checkout -q -b loose
run
exits 0; says 'fresh: this branch tracks no upstream, so freshness cannot be checked'

start "a remote that cannot be fetched exits 2"
git -C "$flake" remote set-url origin "$work/gone.git"
run
exits 2; says 'fresh: could not fetch origin, so it is unknown whether this checkout is behind'

start "a checkout behind its remote exits 0 and names the missing commits"
remote_commit two
run
exits 0
says 'fresh: HEAD is MISSING commits that origin/main has.'
says "$(git -C "$other" log --oneline -1)"
says "  fix with:  git -C $flake pull --ff-only"

start "a checkout ahead of its remote with nothing uncommitted exits 0 and says nothing"
echo local >> "$flake/file"
git -C "$flake" commit -q -am local
run
exits 0; quiet

start "a modified tracked file is reported and an untracked one is not"
echo changed >> "$flake/file"
echo new > "$flake/untracked"
run
exits 0
says 'fresh: deploying uncommitted changes:'
says ' M file'
! grep -qF -- 'untracked' <<< "$out" || bad "said: untracked"

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
