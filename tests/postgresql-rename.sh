#!/usr/bin/env bash
# Runs the database rename against a fake runuser and psql, over a list of
# databases in a file, and checks what each case leaves there, what it sends
# to psql and how it exits.
#
#   bash tests/postgresql-rename.sh scripts/postgresql-rename.sh
set -euo pipefail

rename_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin"
bash_path="$(command -v bash)"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

fake runuser <<'EOF'
[ "$1 $2 $3" = "-u postgres --" ] || { echo "runuser: unexpected $*" >&2; exit 2; }
shift 3
exec "$@"
EOF
# The last argument is the SQL; $WORK/dbs holds one database per line.
fake psql <<'EOF'
sql="${*: -1}"
printf '%s\n' "$sql" >> "$CALLS"
if [ -e "$WORK/down" ]; then
  echo 'psql: error: connection to server failed' >&2
  exit 2
fi
case "$sql" in
  'SELECT 1') echo 1 ;;
  "SELECT 1 FROM pg_database WHERE datname = '"*)
    db="${sql#*datname = \'}"; db="${db%\'}"
    if grep -qxF "$db" "$WORK/dbs"; then echo 1; fi ;;
  "SELECT 1 FROM pg_roles"*) ;;
  'ALTER DATABASE "'*'" RENAME TO "'*'"')
    [ ! -e "$WORK/busy" ] || { echo 'ERROR: database is being accessed by other users' >&2; exit 1; }
    from="${sql#ALTER DATABASE \"}"; from="${from%%\"*}"
    to="${sql##*RENAME TO \"}"; to="${to%\"}"
    sed -i "s/^$from\$/$to/" "$WORK/dbs" ;;
esac
EOF

cases=0 failures=0 name="" problems="" out="" rc=0
calls="$work/calls"

[ "$(PATH="$bin:$PATH" command -v runuser)" = "$bin/runuser" ] || { echo "runuser does not resolve to the fake" >&2; exit 1; }
[ "$(PATH="$bin:$PATH" command -v psql)" = "$bin/psql" ] || { echo "psql does not resolve to the fake" >&2; exit 1; }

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

# run NAME DATABASE...: one run renaming old to new, over a server holding the
# databases given; a systemd script runs under -e, so this does too.
run() {
  finish
  name="$1" problems="" rc=0
  shift
  printf '%s\n' "$@" > "$work/dbs"
  : > "$calls"
  out="$(env -i PATH="$bin:$PATH" WORK="$work" CALLS="$calls" RENAME_PAIRS="old=new" \
    bash -e "$rename_sh" 2>&1)" || rc=$?
  rm -f "$work/down" "$work/busy"
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, not $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
not_says() { ! grep -qF -- "$1" <<< "$out" || bad "said: $1"; }
sent() { grep -qxF -- "$1" "$calls" || bad "never sent: $1"; }
no_alter() { ! grep -q '^ALTER' "$calls" || bad "sent: $(grep '^ALTER' "$calls" | head -n 1)"; }
dbs() { [ "$(sort "$work/dbs" | tr '\n' ' ')" = "$1" ] || bad "left databases: $(sort "$work/dbs" | tr '\n' ' ')"; }

run "only the old database: closes it, renames it and reopens it under the new name" old other
exits 0; says '  old -> new: renamed'; dbs 'new other '
sent 'ALTER DATABASE "old" WITH ALLOW_CONNECTIONS false'
sent 'ALTER DATABASE "old" RENAME TO "new"'
sent 'ALTER DATABASE "new" WITH ALLOW_CONNECTIONS true'
[ "$(grep -n 'ALLOW_CONNECTIONS false' "$calls" | cut -d: -f1)" -lt "$(grep -n 'RENAME TO' "$calls" | cut -d: -f1)" ] \
  || bad "renamed before closing the door"

run "only the new database: already renamed, nothing sent" new
exits 0; says '  old -> new: already renamed'; no_alter; dbs 'new '

run "neither database: nothing to do, nothing sent" other
exits 0; says '  old -> new: neither exists, nothing to do'; no_alter; dbs 'other '

run "both databases: exits 1 and touches neither" old new
exits 1; says 'both old and new exist'; no_alter; dbs 'new old '

touch "$work/down"
run "a server that does not answer exits 1 rather than reading as neither database" old
exits 1; says 'postgres is not answering'; not_says 'neither exists'; no_alter; dbs 'old '

touch "$work/busy"
run "a rename that keeps failing exits 1 and reopens the old database" old
exits 1; says 'old still has connections after 5s'; dbs 'old '
sent 'ALTER DATABASE "old" WITH ALLOW_CONNECTIONS false'
[ "$(grep -n 'RENAME TO' "$calls" | tail -n 1 | cut -d: -f1)" \
  -lt "$(grep -nxF 'ALTER DATABASE "old" WITH ALLOW_CONNECTIONS true' "$calls" | cut -d: -f1)" ] \
  || bad "never reopened old after the last rename attempt"

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
