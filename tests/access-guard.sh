#!/usr/bin/env bash
# Runs the access guard against a closure's etc and a host's etc, both built
# here, with a fake ssh that reaches the host's etc and a fake sh that reads it
# for /etc when the guard runs on the box itself.
#
#   bash tests/access-guard.sh scripts/access-guard.sh
set -euo pipefail

guard_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin"
bash_path="$(command -v bash)"
real_sh="$(command -v sh)"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# $WORK/down makes the host unreachable, $WORK/denied refuses the key; otherwise
# the probe succeeds and the listing runs against $WORK/live/etc. Each call's
# arguments land in $WORK/ssh.log.
fake ssh <<EOF
printf '%s\n' "\$*" >> "\$WORK/ssh.log"
if [ -e "\$WORK/down" ]; then
  echo 'ssh: connect to host box port 22: Connection refused' >&2
  exit 255
fi
if [ -e "\$WORK/denied" ]; then
  echo 'deployer@box: Permission denied (publickey).' >&2
  exit 255
fi
[ "\${*: -1}" = true ] && exit 0
exec $real_sh -s -- "\$WORK/live/etc"
EOF

# The box's own /etc is $WORK/live/etc.
fake sh <<EOF
if [ "\${3:-}" = /etc ]; then
  set -- "\$1" "\$2" "\$WORK/live/etc"
fi
exec $real_sh "\$@"
EOF

for p in ssh sh; do
  [ "$(PATH="$bin:$PATH" command -v "$p")" = "$bin/$p" ] || { echo "$p does not resolve to the fake" >&2; exit 1; }
done

built="$work/built"

# keys SIDE USER LINE...: writes the lines as SIDE's authorized_keys.d/USER.
keys() {
  local dir="$work/$1/etc/ssh/authorized_keys.d" user="$2"
  shift 2
  mkdir -p "$dir"
  printf '%s\n' "$@" > "$dir/$user"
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

# start NAME: a fresh closure, host and ssh log for the next run.
start() {
  finish
  name="$1" problems="" rc=0
  rm -rf "$built" "$work/live" "$work/ssh.log" "$work/down" "$work/denied"
  mkdir -p "$built/etc" "$work/live/etc"
}

# run [VAR=VALUE...] [-- ARG]: runs the guard for the node "node" on "box" with
# the variables the deploy wrapper exports, under -euo pipefail like
# writeShellApplication builds, and the closure as its argument unless -- says otherwise.
run() {
  local vars=() args=("$built")
  while [ $# -gt 0 ]; do
    if [ "$1" = -- ]; then shift; args=("$@"); break; fi
    vars+=("$1"); shift
  done
  out="$(env -i PATH="$bin:$PATH" HOME="$work" WORK="$work" \
    ACCESS_HOST=box ACCESS_SSH_USER=deployer ACCESS_SSH_CONFIG= ACCESS_NODE=node \
    ${vars[@]+"${vars[@]}"} \
    bash -euo pipefail "$guard_sh" ${args[@]+"${args[@]}"} 2>&1)" || rc=$?
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, not $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
not_says() { ! grep -qF -- "$1" <<< "$out" || bad "said: $1"; }
called_ssh() { [ -s "$work/ssh.log" ] || bad "never called ssh"; }
no_ssh() { [ ! -e "$work/ssh.log" ] || bad "called ssh: $(head -n 1 "$work/ssh.log")"; }

start "no closure argument exits 2 with the usage"
run --
exits 2; says 'usage: access-guard <system-toplevel>'; no_ssh

start "a closure with no authorized keys exits 1 before asking the host"
keys built alice '# only a comment'
keys live alice 'ssh-ed25519 AAAAalice alice@laptop'
run
exits 1; says "access-guard: no authorized keys at all in $built -- refusing"; no_ssh

start "a host that refuses the key exits 2: the check did not run"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
touch "$work/denied"
run
exits 2
says 'access-guard: reached deployer@box, but could not authenticate without a prompt.'
says 'The access check did NOT run. Exit 2 says so, which the gate honours;'

start "a host that cannot be reached exits 0 and skips the comparison"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
touch "$work/down"
run
exits 0; says 'access-guard: cannot reach deployer@box, skipping the comparison'; not_says 'keeps every'

start "a host that answers with no authorized keys exits 2 rather than passing"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
run
exits 2
says 'access-guard: deployer@box answered, then listed no authorized keys at all.'
says 'An empty live list would make every removal invisible, so this is not a pass.'

start "a closure that keeps every live key and adds one exits 0 and says so"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop' 'ssh-ed25519 AAAAnew alice@phone'
keys live alice 'ssh-ed25519 AAAAalice alice@laptop'
run
exits 0; says 'access-guard: node keeps every ssh login it has today'; not_says 'REMOVES'; called_ssh

start "a live key the closure lacks is reported as removed and still exits 0"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
keys live alice 'ssh-ed25519 AAAAalice alice@laptop'
keys live bob 'ssh-ed25519 AAAAbob bob@desk'
run
exits 0
says 'access-guard: this deploy REMOVES ssh access on node'
says '  bob            ssh-ed25519 AAAAbob...'
says 'Deliberate? Then carry on. Otherwise fix the config before deploying.'
not_says 'alice          '; not_says 'keeps every'

start "a live .mode sibling and comment line are not keys, so nothing is removed"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
keys live alice '# ssh-ed25519 AAAAold alice@old' 'ssh-ed25519 AAAAalice alice@laptop'
keys live alice.mode 'ssh-ed25519 AAAAmode'
run
exits 0; says 'access-guard: node keeps every ssh login it has today'; not_says 'REMOVES'

start "ACCESS_SSH_CONFIG reaches both ssh calls as -F"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
keys live alice 'ssh-ed25519 AAAAalice alice@laptop'
run ACCESS_SSH_CONFIG="$work/ssh_config"
exits 0
[ "$(grep -cF -- "-F $work/ssh_config -o BatchMode=yes" "$work/ssh.log")" -eq 2 ] \
  || bad "ssh was not called twice with -F: $(cat "$work/ssh.log")"

start "ACCESS_LOCAL=1 compares against this machine's /etc without ssh"
keys built alice 'ssh-ed25519 AAAAalice alice@laptop'
keys live bob 'ssh-ed25519 AAAAbob bob@desk'
touch "$work/down"
run ACCESS_LOCAL=1
exits 0
says 'access-guard: this deploy REMOVES ssh access on node'
says '  bob            ssh-ed25519 AAAAbob...'
not_says 'cannot reach'; no_ssh

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
