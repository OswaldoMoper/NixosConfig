# Checks the spec lib/local.nix writes for the fixture host, then runs
# tests/run-local.sh on scripts/run-local.sh, with that spec for its last case.
{ pkgs, fixture, myLib }:

let
  inherit (pkgs) lib;

  apps = myLib.mkLocalRunApps {
    inherit pkgs;
    nixosConfigurations = { inherit fixture; };
  };
  demo = lib.findFirst (a: a.name == "demo") null fixture.config.webStack.nginx.apps;

  # Each case: a jq filter over the spec that must come out true.
  cases = {
    "the spec is named after the host's attribute" = ''.host == "fixture"'';
    "postgres takes port 5432 when the host sets none" = ".postgres.port == 5432";
    "postgres lists each ensured database once" = ''.postgres.databases == ["demo", "reports"]'';
    "each database is paired with the role ensured for it" =
      ''.postgres.roles == [{database: "demo", role: "demo"}, {database: "reports", role: "reporter"}]'';
    "each age secret carries its agenix path and its vm.secretValues value" = ''
      .secrets == {"demo-db-password": {path: "/run/agenix/demo-db-password", value: "vmtest"},
                   "demo-env": {path: "/run/agenix/demo-env", value: "DEMO_PGPASS=vmtest"}}'';
    "no app is skipped, because both have a unit" = ".skipped == []";
    "the units are the managed app's own and the one the profile app names" =
      ''[.units[].name] == ["demo", "demoprofile-web"]'';
    "the managed app runs its package's <name>-wrapped binary" = ''.units[0].exec == $demoExe'';
    "the profile app runs the ExecStart of the unit its module declares" =
      ''.units[1].exec | test("^/nix/store/[a-z0-9]{32}-demoprofile-web$")'';
    "each unit's environment is the unit's own, with the PATH systemd gives it" = ''
      (.units[0].environment | keys) == ["PATH", "PGDATABASE", "PGHOST", "PGUSER"]
      and (.units[1].environment | keys) == ["MODE", "PATH", "PORT"]
      and all(.units[].environment.PATH; test("-systemd-[^/]*/bin(:|$)"))'';
    "the profile app's port reaches its environment as a string" = ''.units[1].environment.PORT == "3001"'';
    "the managed app's EnvironmentFile is the agenix path of its secret" =
      ''.units[0].environmentFile == .secrets["demo-env"].path and .units[1].environmentFile == null'';
    "the managed app works in its workDir, and the profile app declares none" =
      ''.units[0].workingDirectory == "/var/lib/demo" and .units[1].workingDirectory == null'';
    "a unit without StateDirectory has none in the spec" = "all(.units[]; .stateDirectory == [])";
  };
in
pkgs.runCommand "run-local-test"
  {
    nativeBuildInputs = with pkgs; [
      jq
      shellcheck
    ];
    runner = apps.run-fixture-local.program;
    demoExe = "${demo.package}/bin/demo-wrapped";
  }
  ''
    spec=$(sed -n 's/^export LOCAL_SPEC=//p' "$runner")
    [ -f "$spec" ] || { echo "no LOCAL_SPEC in $runner" >&2; exit 1; }
    fail=0
    check() {
      if jq -e --arg demoExe "$demoExe" "$2" "$spec" > /dev/null; then
        printf 'ok    %s\n' "$1"
      else
        printf 'FAIL  %s\n' "$1"
        fail=1
      fi
    }
    ${lib.concatStrings (lib.mapAttrsToList (name: filter: ''
      check ${lib.escapeShellArg name} ${lib.escapeShellArg filter}
    '') cases)}

    shellcheck -s bash ${./run-local.sh}
    bash ${./run-local.sh} ${../scripts/run-local.sh} "$spec" || fail=1
    if [ "$fail" = 1 ]; then exit 1; fi
    touch "$out"
  ''
