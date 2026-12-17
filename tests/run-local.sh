#!/usr/bin/env bash
# Runs the local runner against fake initdb, pg_ctl, psql and createdb and a
# fake shell in place of each app, and checks what it set up, what each app was
# started with and what it left behind. A spec given as the second argument
# (the fixture's, from tests/run-local.nix) gets one run of its own.
#
#   bash tests/run-local.sh scripts/run-local.sh [spec.json]
set -euo pipefail

run_sh="$(realpath "$1")"
fixture_spec="${2:-}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin" "$work/home" "$work/tmp"
bash_path="$(command -v bash)"
sleep_path="$(command -v sleep)"
calls="$work/calls"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# Each fake logs one line to $CALLS.
fake initdb <<'EOF'
echo "initdb $*" >> "$CALLS"
EOF
fake pg_ctl <<'EOF'
echo "pg_ctl $*" >> "$CALLS"
EOF
# A role listed in FAKE_ROLES already exists.
fake psql <<'EOF'
echo "psql $*" >> "$CALLS"
case "$*" in
  *-tAc*)
    for r in $FAKE_ROLES; do
      case "$*" in *"rolname = '$r'"*) echo 1 ;; esac
    done
    ;;
esac
EOF
fake createdb <<'EOF'
echo "createdb $*" >> "$CALLS"
EOF
# The app gets env -i, so the log path is written in. An app whose environment
# sets HOLD stays up that many seconds and logs when it finishes.
fake app-shell <<EOF
log="$calls"
echo "app cwd=\$PWD cmd=\$2" >> "\$log"
while IFS= read -r -d '' kv; do
  echo "env \$kv" >> "\$log"
done < /proc/\$\$/environ
if [ -n "\${STATE_DIRECTORY:-}" ] && [ -d "\$STATE_DIRECTORY" ]; then
  for d in "\$STATE_DIRECTORY"/*/ "\$STATE_DIRECTORY"/*/*/; do
    [ -d "\$d" ] && echo "dir \${d#"\$STATE_DIRECTORY"/}" >> "\$log"
  done
fi
if [ -n "\${HOLD:-}" ]; then
  "$sleep_path" "\$HOLD"
  echo "app finished" >> "\$log"
fi
EOF

for p in initdb pg_ctl psql createdb; do
  [ "$(PATH="$bin:$PATH" command -v "$p")" = "$bin/$p" ] || { echo "$p does not resolve to the fake" >&2; exit 1; }
done

cases=0 failures=0 name="" problems="" out="" rc=0 run_dir=""
spec="$work/spec.json"

finish() {
  [ -n "$name" ] || return 0
  cases=$((cases + 1))
  if [ -z "$problems" ]; then
    echo "ok    $name"
  else
    failures=$((failures + 1))
    printf 'FAIL  %s%s\n' "$name" "$problems"
    printf '%s\n' "$out" | tail -n 12 | sed 's/^/      | /'
    sed 's/^/      > /' "$calls"
  fi
  name=""
}

# Called only in a subshell; the exec makes that pid the runner, so a kill reaches it.
runner_env() {
  exec env -i PATH="$bin:$PATH" HOME="$work/home" XDG_CONFIG_HOME="$work/home/.config" \
    TMPDIR="$work/tmp" CALLS="$calls" LOCAL_SPEC="$1" LOCAL_SHELL="$bin/app-shell" "${@:2}" \
    bash -euo pipefail "$run_sh"
}

# run NAME [VAR=value ...]: one run on $spec (or $SPEC_FILE), judged by the
# assertions after it.
run() {
  finish
  name="$1" problems="" rc=0
  shift
  : > "$calls"
  out="$(cd "$work" && runner_env "${SPEC_FILE:-$spec}" "$@" 2>&1)" || rc=$?
  run_dir="$(sed -n 's/^running .* locally in //p' <<< "$out")"
}

bad() { problems="$problems"$'\n'"      - $*"; }
exits() { [ "$rc" -eq "$1" ] || bad "exited $rc, expected $1"; }
logged() { grep -qxF -- "$1" "$calls" || bad "never logged: $1"; }
not_logged() { ! grep -qE -- "$1" "$calls" || bad "logged: $1"; }
says() { grep -qF -- "$1" <<< "$out" || bad "never said: $1"; }
cleaned() { [ -n "$run_dir" ] && [ ! -e "$run_dir" ] || bad "left ${run_dir:-no run directory} behind"; }

# A unit with nothing but a name and a command.
bare_unit='{"name": "web", "exec": "/opt/web --serve", "environment": {}, "environmentFile": null,
            "workingDirectory": null, "stateDirectory": []}'

cat > "$spec" <<EOF
{"host": "plain", "postgres": null, "secrets": {}, "skipped": [], "units": [$bare_unit]}
EOF
run "without postgres no cluster starts, and the app runs in the run directory with only STATE_DIRECTORY"
exits 0
not_logged '^(initdb|pg_ctl|psql|createdb) '
logged "app cwd=$run_dir cmd=exec /opt/web --serve"
logged "env STATE_DIRECTORY=$run_dir/state"
[ "$(grep -c '^env ' "$calls")" -eq 1 ] || bad "the app got more than STATE_DIRECTORY"
says "starting web"
cleaned

cat > "$spec" <<EOF
{"host": "db", "postgres": {"port": 5433, "databases": [], "roles": []}, "secrets": {}, "skipped": [],
 "units": [{"name": "web", "exec": "/opt/web", "environment": {"DB_PGHOST": "10.0.0.1", "DB_PGPORT": "5432", "LANG": "C"},
            "environmentFile": null, "workingDirectory": null, "stateDirectory": []}]}
EOF
run "postgres starts its own cluster on the declared port, on a socket in the run directory, and stops on exit"
exits 0
logged "initdb -D $run_dir/pg -U postgres --auth=trust --encoding=UTF8"
logged "pg_ctl -D $run_dir/pg -l $run_dir/pg.log -o -p 5433 -k $run_dir -c listen_addresses= -w start"
logged "pg_ctl -D $run_dir/pg -m immediate stop"
says "postgres on $run_dir (unix socket, port 5433, no TCP)"
cleaned
run "the app gets PGHOST and PGPORT of the cluster, and a variable ending in PGHOST or PGPORT is pointed at it too"
logged "env PGHOST=$run_dir"
logged "env PGPORT=5433"
logged "env DB_PGHOST=$run_dir"
logged "env DB_PGPORT=5433"
logged "env LANG=C"
run "LOCAL_PG_PORT wins over the declared port" LOCAL_PG_PORT=6000
exits 0
logged "pg_ctl -D $run_dir/pg -l $run_dir/pg.log -o -p 6000 -k $run_dir -c listen_addresses= -w start"
logged "env PGPORT=6000"

cat > "$spec" <<EOF
{"host": "db", "postgres": {"port": 5432, "databases": ["app", "shared", "scratch"],
                            "roles": [{"database": "app", "role": "app"}, {"database": "shared", "role": "owner"}]},
 "secrets": {}, "skipped": [], "units": [$bare_unit]}
EOF
run "a database with a role not yet there gets the role created, then the database owned by it" FAKE_ROLES=owner
exits 0
logged "psql -h $run_dir -p 5432 -U postgres -d postgres -q -c create role \"app\" login"
logged "createdb -h $run_dir -p 5432 -U postgres -O app app"
says "database app owned by app"
run "a database whose role exists gets only the database, owned by it" FAKE_ROLES=owner
not_logged 'create role "owner"'
logged "createdb -h $run_dir -p 5432 -U postgres -O owner shared"
run "a database with no role is created without an owner" FAKE_ROLES=owner
logged "createdb -h $run_dir -p 5432 -U postgres scratch"
says "database scratch"

cat > "$spec" <<EOF
{"host": "half", "postgres": null, "secrets": {}, "skipped": ["Profiled"], "units": [$bare_unit]}
EOF
run "an app without a unit is named as skipped, and the rest still run"
exits 0
says "skipping Profiled: no unit."
logged "app cwd=$run_dir cmd=exec /opt/web --serve"

cat > "$spec" <<EOF
{"host": "empty", "postgres": {"port": 5432, "databases": [], "roles": []}, "secrets": {}, "skipped": ["Profiled"], "units": []}
EOF
run "no units exits 1 saying there is nothing to run, and still stops the cluster and removes the run directory"
exits 1
says "nothing to run for empty"
logged "pg_ctl -D $run_dir/pg -m immediate stop"
not_logged '^app '
cleaned

cat > "$spec" <<EOF
{"host": "state", "postgres": null, "secrets": {}, "skipped": [],
 "units": [{"name": "keeper", "exec": "/opt/keeper --data /var/lib/keeper/data --other /var/lib/other",
            "environment": {"UPLOADS": "/var/lib/keeper/uploads"}, "environmentFile": null,
            "workingDirectory": "/var/lib/keeper", "stateDirectory": ["keeper", "keeper/cache"]}]}
EOF
run "a StateDirectory moves under the run directory in the command, the environment and the working directory, and nothing else does"
exits 0
logged "app cwd=$run_dir/state/keeper cmd=exec /opt/keeper --data $run_dir/state/keeper/data --other /var/lib/other"
logged "env UPLOADS=$run_dir/state/keeper/uploads"
logged "dir keeper/"
logged "dir keeper/cache/"

cat > "$spec" <<EOF
{"host": "sec", "postgres": null,
 "secrets": {"app-env": {"path": "/run/agenix/app-env", "value": "# comment\n\nTOKEN=abc\nMODE=test"}},
 "skipped": [],
 "units": [{"name": "web", "exec": "/opt/web", "environment": {}, "environmentFile": "/run/agenix/app-env",
            "workingDirectory": null, "stateDirectory": []},
           {"name": "other", "exec": "/opt/other", "environment": {}, "environmentFile": "/run/agenix/missing",
            "workingDirectory": null, "stateDirectory": []}]}
EOF
run "an EnvironmentFile that is a declared secret adds its lines, without blanks or comments"
exits 0
logged "env TOKEN=abc"
logged "env MODE=test"
not_logged '^env #'
run "an EnvironmentFile nothing declared is warned about, and its app still starts"
says "warning: other wants /run/agenix/missing, which nothing declared"
logged "app cwd=$run_dir cmd=exec /opt/other"

cat > "$spec" <<EOF
{"host": "held", "postgres": {"port": 5432, "databases": [], "roles": []}, "secrets": {}, "skipped": [],
 "units": [{"name": "web", "exec": "/opt/web", "environment": {"HOLD": "3"}, "environmentFile": null,
            "workingDirectory": null, "stateDirectory": []}]}
EOF
finish
name="TERM stops the running app and the cluster, and removes the run directory" problems="" rc=0
: > "$calls"
(cd "$work" && runner_env "$spec") > "$work/held.out" 2>&1 &
pid=$!
for _ in $(seq 50); do grep -q "^app " "$calls" && break; "$sleep_path" 0.1; done
"$sleep_path" 0.5
kill -TERM "$pid"
wait "$pid" || rc=$?
"$sleep_path" 4
out="$(cat "$work/held.out")"
run_dir="$(sed -n 's/^running .* locally in //p' <<< "$out")"
exits 143
logged "app cwd=$run_dir cmd=exec /opt/web"
logged "pg_ctl -D $run_dir/pg -m immediate stop"
not_logged '^app finished$'
cleaned

if [ -n "$fixture_spec" ]; then
  SPEC_FILE="$fixture_spec" run "the fixture's spec: its two databases with their owners, and demoprofile-web started in the run directory"
  exits 0
  logged "createdb -h $run_dir -p 5432 -U postgres -O demo demo"
  logged "createdb -h $run_dir -p 5432 -U postgres -O reporter reports"
  logged "env PORT=3001"
  logged "env PGHOST=$run_dir"
  cleaned
fi

finish
echo "$((cases - failures)) of $cases cases pass"
[ "$failures" -eq 0 ]
