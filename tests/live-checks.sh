#!/usr/bin/env bash
# Runs the live checks against a fake ssh, sudo and psql: the census on this
# machine (LIVE_LOCAL=1), and the pre-deploy checks through the fake ssh.
#
#   bash tests/live-checks.sh scripts/live-checks.sh
set -euo pipefail

checks_sh="$(realpath "$1")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin"
bash_path="$(command -v bash)"

fake() {
  { printf '#!%s\n' "$bash_path"; cat; } > "$bin/$1"
  chmod +x "$bin/$1"
}

# Each fake logs one line to $CALLS.
#
# FAKE_SSH_ERR makes ssh fail with that message, as it does before running
# anything; otherwise the remote command runs here, under the fake sudo.
# FAKE_RUN is a directory standing in for the host's /run.
fake ssh <<'EOF'
echo "ssh $*" >> "$CALLS"
if [ -n "${FAKE_SSH_ERR:-}" ]; then
  echo "$FAKE_SSH_ERR" >&2
  exit 255
fi
while [ "$#" -gt 0 ]; do
  case "$1" in -o | -F) shift 2 ;; *) break ;; esac
done
shift
cmd="$*"
if [ -n "${FAKE_RUN:-}" ]; then cmd="${cmd//\/run\//$FAKE_RUN/}"; fi
exec sh -c "$cmd"
EOF
# FAKE_SUDO_FAIL refuses every command, as sudo -n does with no rule for the
# account; FAKE_LS_FAIL fails only the listing, as for a directory that is
# there and cannot be read.
fake sudo <<'EOF'
echo "sudo $*" >> "$CALLS"
if [ "${FAKE_SUDO_FAIL:-0}" = 1 ]; then
  echo 'sudo: a password is required' >&2
  exit 1
fi
[ "$1" = -n ] && shift
[ "$1" = -u ] && shift 2
if [ "$1" = ls ] && [ "${FAKE_LS_FAIL:-0}" = 1 ]; then
  echo "ls: cannot open directory: Permission denied" >&2
  exit 2
fi
exec "$@"
EOF
# Called as psql -tAc <query> [database]. FAKE_PSQL_DOWN is a server that is
# not answering; FAKE_PG_NUM is server_version_num; FAKE_PG_ROLES and
# FAKE_PG_DATABASES are the names that exist, space-separated;
# FAKE_PG_NAMES_<db> are the tables in public of <db> and FAKE_PG_ROWS_<table>
# is its row count.
fake psql <<'EOF'
echo "psql $*" >> "$CALLS"
if [ "${FAKE_PSQL_DOWN:-0}" = 1 ]; then
  echo 'psql: error: connection to server on socket failed: No such file or directory' >&2
  exit 2
fi
name="${2#*=\'}"
name="${name%\'}"
case "$2" in
  'SHOW server_version_num') echo "${FAKE_PG_NUM-160004}" ;;
  'SELECT 1') echo 1 ;;
  'SELECT 1 FROM pg_roles WHERE rolname='*)
    case " ${FAKE_PG_ROLES-} " in *" $name "*) echo 1 ;; esac ;;
  'SELECT 1 FROM pg_database WHERE datname='*)
    case " ${FAKE_PG_DATABASES-} " in *" $name "*) echo 1 ;; esac ;;
  'SELECT count(*) FROM information_schema.tables'*) echo "${FAKE_PG_TABLES-3}" ;;
  'SELECT count(*) FROM '*)
    var="FAKE_PG_ROWS_${2##* }"
    echo "${!var-}" ;;
  'SELECT tablename'*)
    var="FAKE_PG_NAMES_${3-}"
    echo "${!var-}" ;;
  'SELECT datcollversion'*) echo "${FAKE_PG_COLL_BUILT-}" ;;
  'SELECT pg_database_collation_actual_version'*) echo "${FAKE_PG_COLL_NOW-}" ;;
  'SELECT pg_get_userbyid'*) echo "${FAKE_PG_OWNER-}" ;;
esac
exit 0
EOF
# FAKE_UNITS_DOWN is the units that are not active, space-separated.
fake systemctl <<'EOF'
echo "systemctl $*" >> "$CALLS"
case " ${FAKE_UNITS_DOWN-} " in *" $3 "*) exit 3 ;; esac
exit 0
EOF

full="$work/full"
empty="$work/empty"
gone="$work/gone"
mkdir -p "$full" "$empty"
touch "$full/a" "$full/.b"

# Data dirs: one holding a version 16 cluster, one with no cluster, one absent.
data16="$work/data16"
data_empty="$work/data-empty"
data_gone="$work/data-gone"
mkdir -p "$data16" "$data_empty"
echo 16 > "$data16/PG_VERSION"

# Fake /run trees. Every part is a symlink to a file, so two systems point at
# the same kernel when their links do, whatever their own directories are.
mkdir -p "$work/store"
for f in kernel initrd kernel-modules old-kernel old-modules; do touch "$work/store/$f"; done
# mkrun <dir> <system> <part=file>...
mkrun() {
  local dir="$1" system="$2" spec
  shift 2
  mkdir -p "$dir/$system"
  for spec in "$@"; do ln -s "$work/store/${spec#*=}" "$dir/$system/${spec%%=*}"; done
}
same_parts=(kernel=kernel initrd=initrd kernel-modules=kernel-modules)
run_same="$work/run-same"
mkrun "$run_same" booted-system "${same_parts[@]}"
mkrun "$run_same" current-system "${same_parts[@]}"
run_kernel="$work/run-kernel"
mkrun "$run_kernel" booted-system kernel=old-kernel initrd=initrd kernel-modules=kernel-modules
mkrun "$run_kernel" current-system "${same_parts[@]}"
run_two="$work/run-two"
mkrun "$run_two" booted-system kernel=old-kernel initrd=initrd kernel-modules=old-modules
mkrun "$run_two" current-system "${same_parts[@]}"
run_one="$work/run-one"
mkrun "$run_one" booted-system kernel=kernel
mkrun "$run_one" current-system kernel=kernel
run_none="$work/run-none"
mkdir -p "$run_none"

failures=0
out=""
err=""
rc=0
case_name=""

failed() {
  printf 'FAIL %s: %s\n' "$case_name" "$1"
  failures=$((failures + 1))
}

# The way the deploy runs it: the script body under writeShellApplication's
# errexit, nounset and pipefail. Leaves stdout in $out, stderr in $err and the
# exit code in $rc.
live() {
  case_name="$1"
  shift
  : > "$work/calls"
  rc=0
  env PATH="$bin:$PATH" CALLS="$work/calls" LIVE_NODE=node \
    LIVE_SSH_USER=admin LIVE_HOST=host "$@" \
    bash -euo pipefail "$checks_sh" > "$work/out" 2> "$work/err" || rc=$?
  out="$(cat "$work/out")"
  err="$(cat "$work/err")"
}

run() {
  live "$1" LIVE_MODE=census LIVE_LOCAL=1 "${@:2}"
  if [ "$rc" -ne 0 ]; then failed "the census exited $rc"; fi
}

# Through the fake ssh, pinning major 16 over a data dir that holds a 16 cluster.
pre() {
  live "$1" LIVE_MODE=pre-deploy LIVE_PG_MAJOR=16 LIVE_DATA_DIR="$data16" "${@:2}"
}

verify() {
  live "$1" LIVE_MODE=verify "${@:2}"
}

prints() {
  if [ "$out" != "$(printf '%b' "$1")" ]; then
    failed "$(printf 'printed\n%s\nexpected\n%b' "$out" "$1")"
  fi
}

exits() { [ "$rc" -eq "$1" ] || failed "exited $rc, expected $1"; }
says() { grep -qF -- "$1" <<< "$out$err" || failed "never said: $1"; }
not_says() { ! grep -qF -- "$1" <<< "$out$err" || failed "said: $1"; }
called() { grep -qE -- "$1" "$work/calls" || failed "no call matched $1"; }
not_called() { ! grep -qE -- "$1" "$work/calls" || failed "a call matched $1"; }

run "a directory with entries is counted through sudo -n" LIVE_CENSUS_FILES="$full"
prints "files $full 2"
called "^sudo -n ls -A $full\$"

run "an empty directory and a missing one both have no entries" LIVE_CENSUS_FILES="$empty $gone"
prints "files $empty 0\nfiles $gone 0"

run "sudo refusing is not an answer" LIVE_CENSUS_FILES="$full $gone" FAKE_SUDO_FAIL=1
prints "files $full unknown\nfiles $gone unknown"

run "a directory that is there and cannot be listed is not an answer" LIVE_CENSUS_FILES="$full" FAKE_LS_FAIL=1
prints "files $full unknown"

run "each database's tables in public are listed, in the order the databases are given" \
  LIVE_DATABASES="appdb otherdb" FAKE_PG_NAMES_appdb="a b" FAKE_PG_NAMES_otherdb=c
prints "table appdb a\ntable appdb b\ntable otherdb c"

run "rows are counted in the first database only" \
  LIVE_DATABASES="appdb otherdb" LIVE_CENSUS_ROWS="users orders" \
  FAKE_PG_ROWS_users=5 FAKE_PG_ROWS_orders=0
prints "rows users 5\nrows orders 0"
called "^psql -tAc SELECT count\\(\\*\\) FROM users appdb\$"
not_called "FROM (users|orders) otherdb"

run "rows with no database listed are counted without naming one" \
  LIVE_CENSUS_ROWS=users FAKE_PG_ROWS_users=7
prints "rows users 7"
called "^psql -tAc SELECT count\\(\\*\\) FROM users\$"

run "a server that does not answer gives no tables and unknown rows" \
  LIVE_DATABASES=appdb LIVE_CENSUS_ROWS=users FAKE_PSQL_DOWN=1
prints "rows users unknown"

pre "a host that does not answer is unreachable, and nothing else is asked" \
  FAKE_SSH_ERR="ssh: connect to host host port 22: Connection timed out"
exits 1
says "cannot reach admin@host over ssh"
not_says "could not authenticate"
not_called "^psql"

pre "Permission denied is a host reached that refused the key, not an unreachable one" \
  FAKE_SSH_ERR="admin@host: Permission denied (publickey)."
exits 1
says "reached admin@host, but could not authenticate without a prompt"
not_says "cannot reach"
not_called "^psql"

pre "LIVE_LOCAL asks this machine without ssh, which would fail here" \
  LIVE_LOCAL=1 FAKE_SSH_ERR="ssh: connect to host host port 22: Connection timed out"
exits 0
says "running on the machine itself"
not_called "^ssh "
called "^psql -tAc SHOW server_version_num\$"

pre "the pinned major over a data dir that is there passes"
exits 0
says "postgres major 16 matches the pin"
says "data dir $data16 exists"
called "^sudo -u postgres test -d $data16\$"

pre "a server_version_num that is not a number is unreadable" FAKE_PG_NUM=
exits 1
says "could not read server_version_num (got '')"

pre "another major over a data dir holding the pinned one orphans the live cluster" FAKE_PG_NUM=150004
exits 1
says "postgres major is 15 but the config pins 16, and $data16 already holds a version 16 cluster"

pre "another major over a data dir with no cluster and no backup asks for GATE_MIGRATE" \
  FAKE_PG_NUM=150004 LIVE_DATA_DIR="$data_empty"
exits 1
says "and $data_empty holds no cluster: deploying would start an empty one"
says "GATE_SKIP_PREFLIGHT=1 GATE_MIGRATE=1"
not_says "declares a backup"

pre "another major over a data dir with no cluster and a backup points at the restore" \
  FAKE_PG_NUM=150004 LIVE_DATA_DIR="$data_empty" LIVE_HAS_BACKUP=1
exits 1
says "This node declares a backup, so re-run with GATE_SKIP_PREFLIGHT=1"
not_says "GATE_MIGRATE"

pre "a data dir that is not there fails" LIVE_DATA_DIR="$data_gone"
exits 1
says "data dir $data_gone is missing"

pre "a role and a database only under their old names will be renamed" \
  LIVE_ROLE_RENAMES=olduser=newuser LIVE_RENAMES=olddb=newdb \
  FAKE_PG_ROLES=olduser FAKE_PG_DATABASES=olddb
exits 0
says "role olduser is there and will be renamed to newuser"
says "database olddb is there and will be renamed to newdb"

pre "a role and a database only under their new names are already renamed" \
  LIVE_ROLE_RENAMES=olduser=newuser LIVE_RENAMES=olddb=newdb \
  FAKE_PG_ROLES=newuser FAKE_PG_DATABASES=newdb
exits 0
says "role newuser is already renamed"
says "database newdb is already renamed"

pre "a role and a database under neither name warn and pass" \
  LIVE_ROLE_RENAMES=olduser=newuser LIVE_RENAMES=olddb=newdb
exits 0
says "WARN  neither role olduser nor newuser exists"
says "WARN  neither database olddb nor newdb exists"

pre "a role and a database under both names fail" \
  LIVE_ROLE_RENAMES=olduser=newuser LIVE_RENAMES=olddb=newdb \
  FAKE_PG_ROLES="olduser newuser" FAKE_PG_DATABASES="olddb newdb"
exits 1
says "FAIL  both roles olduser and newuser exist"
says "FAIL  both databases olddb and newdb exist"

pre "a postgres that does not answer is not read as nothing to rename" \
  LIVE_PG_MAJOR= LIVE_ROLE_RENAMES=olduser=newuser LIVE_RENAMES=olddb=newdb FAKE_PSQL_DOWN=1
exits 1
says "postgres is not answering"
not_says "neither"
not_called "rolname=|datname="

verify "a unit that is active passes" LIVE_UNITS="app"
exits 0
says "unit app is active"
called "^systemctl is-active --quiet app\$"

verify "a unit that is not active fails, and the active one beside it still passes" \
  LIVE_UNITS="app worker" FAKE_UNITS_DOWN=worker
exits 1
says "unit worker is not active"
says "unit app is active"

verify "a database that does not exist fails and its tables are not counted" LIVE_DATABASES=appdb
exits 1
says "database appdb does not exist"
not_called "information_schema"

verify "a database with tables in public passes" LIVE_DATABASES=appdb FAKE_PG_DATABASES=appdb
exits 0
says "database appdb has 3 tables in public"

verify "a database whose public is empty fails" \
  LIVE_DATABASES=appdb FAKE_PG_DATABASES=appdb FAKE_PG_TABLES=0
exits 1
says "database appdb exists but public is empty"

verify "a collation version that moved warns and still passes" \
  LIVE_DATABASES=appdb FAKE_PG_DATABASES=appdb FAKE_PG_COLL_BUILT=2.38 FAKE_PG_COLL_NOW=2.40
exits 0
says "WARN  database appdb was built with collation 2.38 and the OS now provides 2.40"
says "REINDEX DATABASE CONCURRENTLY appdb"

verify "a collation version that did not move is not warned about" \
  LIVE_DATABASES=appdb FAKE_PG_DATABASES=appdb FAKE_PG_COLL_BUILT=2.40 FAKE_PG_COLL_NOW=2.40
exits 0
not_says "collation"

verify "an owner role that does not exist fails and the owner is not asked" \
  LIVE_DB_OWNERS=appdb=approle
exits 1
says "role approle does not exist, so appdb has nobody to connect as"
not_called "pg_get_userbyid"

verify "a database owned by another role fails" \
  LIVE_DB_OWNERS=appdb=approle FAKE_PG_ROLES=approle FAKE_PG_OWNER=postgres
exits 1
says "database appdb is owned by postgres, expected approle"

verify "a role that owns its database passes" \
  LIVE_DB_OWNERS=appdb=approle FAKE_PG_ROLES=approle FAKE_PG_OWNER=approle
exits 0
says "role approle exists and owns appdb"

verify "booted and current systems with the same kernel, initrd and modules need no reboot" \
  FAKE_RUN="$run_same"
exits 0
says "ok    booted kernel, initrd and modules match the configuration (3 of 3 comparable)"
not_says "needs a reboot"

verify "an older kernel than configured warns for the kernel alone and passes" FAKE_RUN="$run_kernel"
exits 0
says "WARN  this host is running an older kernel than it is configured with, so it needs a reboot"
not_says "older kernel,"
not_says "match the configuration"

verify "several older parts are listed in kernel, initrd, modules order" FAKE_RUN="$run_two"
exits 0
says "an older kernel, kernel-modules than it is configured with"

verify "a part missing from both existing systems is read as differing" FAKE_RUN="$run_one"
exits 0
says "an older initrd, kernel-modules than it is configured with"
not_says "older kernel"

verify "a host exposing none of the parts warns that a reboot is unknown" FAKE_RUN="$run_none"
exits 0
says "WARN  could not read either of /run/booted-system and /run/current-system, so whether this host needs a reboot is unknown"
not_says "match the configuration"

if [ "$failures" -gt 0 ]; then
  printf '%s failure(s)\n' "$failures"
  exit 1
fi
printf 'live-checks: all cases passed\n'
