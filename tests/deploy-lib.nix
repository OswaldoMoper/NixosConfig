# Checks what lib/deploy.nix and lib/units.nix make of the fixture host: its
# deploy node, its app units and what the deploy gate's wrapper exports.
{ pkgs, fixture, myLib }:

let
  inherit (pkgs) lib;
  inherit (import ../lib/units.nix) unitOf appUnitsOf;

  cfg = fixture.config;
  app = name: lib.findFirst (a: a.name == name) null cfg.webStack.nginx.apps;
  nodes = myLib.mkDeployNodes { inherit fixture; };
  system = nodes.fixture.profiles.system;
  rolledBack = (myLib.mkDeployNodes {
    fixture = fixture.extendModules { modules = [ { deployment.fixture.profiles.system.magicRollback = false; } ]; };
  }).fixture.profiles.system;
  declared = cfg.deployment.fixture;

  apps = myLib.mkPreDeployApps {
    inherit pkgs;
    nixosConfigurations = { inherit fixture; };
    deployPkg = pkgs.writeShellScriptBin "deploy" "exit 0";
  };

  cases = {
    "two hosts declaring the same deploy node throw" =
      !(builtins.tryEval (myLib.mkDeployNodes { a = fixture; b = fixture; })).success;
    "a null magicRollback and autoRollback are left out of the profile" =
      lib.attrNames system == [ "path" "sshUser" "user" ];
    "a magicRollback that is set reaches the profile" =
      rolledBack ? magicRollback && rolledBack.magicRollback == false && !(rolledBack ? autoRollback);
    "a managed app is its own unit" = unitOf (app "demo") == "demo";
    "a profile app is the unit it names" = unitOf (app "DemoProfile") == "demoprofile-web";
    "a profile app without a unit has none" = unitOf ((app "DemoProfile") // { unit = null; }) == null;
    "the fixture's app units are demo and demoprofile-web" =
      appUnitsOf cfg == [ "demo" "demoprofile-web" ];
    "a host without webStack has no app units" = appUnitsOf { } == [ ];
    "/etc/deploy-gate/app-units lists the fixture's app units" =
      cfg.environment.etc."deploy-gate/app-units".text == "demo demoprofile-web\n";
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);

  # Each case: the file (a shell variable below) and the lines it must hold, exactly.
  holds = {
    "the wrapper exports the backup of the fixture" = {
      file = "$wrapper";
      lines = [
        "export GATE_BACKUP_BIN=${lib.getExe declared.backup.package}"
        "export GATE_BACKUP_APP=demo"
        "export GATE_BACKUP_CONFIG=/run/secrets/cattleServer"
      ];
    };
    "the wrapper exports the schema of the fixture, on the app's database" = {
      file = "$wrapper";
      lines = [
        "export GATE_SCHEMA_BIN=${lib.getExe declared.schema.package}"
        "export GATE_SCHEMA_USER=admin"
        "export GATE_SCHEMA_DATABASE=demo"
      ];
    };
    "the wrapper exports the census rows of the fixture" = {
      file = "$wrapper";
      lines = [ "export GATE_CENSUS_ROWS=account" ];
    };
    "the census check counts the fixture's rows and files" = {
      file = "$census";
      lines = [
        "export LIVE_CENSUS_ROWS=account"
        "export LIVE_CENSUS_FILES=/var/lib/demo/uploads"
      ];
    };
    "the wrapper exports the pins guard of the fixture" = {
      file = "$wrapper";
      lines = [ "export GATE_PINS=${apps.pre-deploy-fixture-pins.program}" ];
    };
    "the pins guard compares the fixture's app inputs on its node and address" = {
      file = "$pins";
      lines = [
        "export PINS_NODE=fixture"
        "export PINS_APPS=demo"
        ": \"\${PINS_HOST:=203.0.113.10}\""
      ];
    };
    "the wrapper exports the node's ssh user unless GATE_SSH_USER is set" = {
      file = "$wrapper";
      lines = [ "export GATE_HOST_USER=\"\${GATE_SSH_USER:-admin}\"" ];
    };
  };
in
pkgs.runCommand "deploy-lib-test" {
  inherit report;
  wrapper = apps.deploy-fixture.program;
  pins = apps.pre-deploy-fixture-pins.program;
} ''
  printf '%s' "$report"
  fail=0
  if grep -q '^FAIL' <<< "$report"; then fail=1; fi
  check() {
    local name=$1; shift
    if "$@"; then printf 'ok    %s\n' "$name"; else printf 'FAIL  %s\n' "$name"; fail=1; fi
  }
  has() {
    local file=$1; shift
    [ -f "$file" ] || return 1
    for line in "$@"; do grep -qxF -- "$line" "$file" || return 1; done
  }

  census=$(sed -n 's/^export GATE_CENSUS=//p' "$wrapper")
  check "the census check is the fixture's own" \
    grep -qxE '/nix/store/[a-z0-9]{32}-census-fixture-live/bin/census-fixture-live' <<< "$census"
  ${lib.concatStrings (lib.mapAttrsToList (name: c: ''
    check ${lib.escapeShellArg name} has "${c.file}" ${lib.escapeShellArgs c.lines}
  '') holds)}
  if [ "$fail" = 1 ]; then exit 1; fi
  touch "$out"
''
