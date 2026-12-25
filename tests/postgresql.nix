# Extends the fixture host with the least that trips each of postgresql's
# assertions, and checks its pg_hba and which of its units exist.
{ pkgs, fixture }:

let
  inherit (pkgs) lib;

  failed = host: map (a: a.message) (lib.filter (a: !a.assertion) host.config.assertions);
  trips = text: module:
    let r = builtins.tryEval (lib.any (lib.hasInfix text) (failed (fixture.extendModules { modules = [ module ]; })));
    in r.success && r.value;

  extended = module: (fixture.extendModules { modules = [ module ]; }).config;
  units = cfg: cfg.systemd.services;

  cases = {
    "the fixture trips no postgresql assertion" =
      lib.filter (lib.hasPrefix "postgresql") (failed fixture) == [ ];
    "initialSetup without a password file trips an assertion" =
      trips "postgresql.initialSetup requires role, passwordFile and database" {
        postgresql.initialSetup = { enable = true; database = "setup"; role = "setup"; };
      };
    "initialSetup with a dumpFile trips an assertion" =
      trips "initialSetup and dumpFile can't be used together" {
        postgresql.initialSetup = {
          enable = true;
          database = "setup";
          role = "setup";
          passwordFile = "/run/secrets/setup-db-password";
        };
        postgresql.dumpFile = "/var/lib/dump.sql";
      };
    "an ensure entry without a database trips an assertion" =
      trips "every entry needs a database and a role" {
        postgresql.ensure = [ { database = ""; role = "empty"; } ];
      };
    "two ensure entries for one database trip an assertion" =
      trips "two entries name the same database" {
        postgresql.ensure = [ { database = "reports"; role = "other"; } ];
      };
    "a database renamed to itself trips an assertion" =
      trips "postgresql.renames: a rename needs two different names" {
        postgresql.renames = [ { from = "old"; to = "old"; } ];
      };
    "a database in two renames trips an assertion" =
      trips "a database appears twice" {
        postgresql.renames = [ { from = "a"; to = "b"; } { from = "b"; to = "c"; } ];
      };
    "renaming away a declared database trips an assertion" =
      trips "a database being renamed away is still declared" {
        postgresql.renames = [ { from = "reports"; to = "reports_db"; } ];
      };
    "a role renamed to itself trips an assertion" =
      trips "postgresql.roleRenames: a rename needs two different names" {
        postgresql.roleRenames = [ { from = "old"; to = "old"; } ];
      };
    "a role in two renames trips an assertion" =
      trips "a role appears twice" {
        postgresql.roleRenames = [ { from = "a"; to = "b"; } { from = "b"; to = "c"; } ];
      };
    "renaming away a declared role trips an assertion" =
      trips "a role being renamed away is still declared" {
        postgresql.roleRenames = [ { from = "reporter"; to = "reports_reader"; } ];
      };
    "a role renamed under md5 without a password file trips an assertion naming it" =
      trips "the rename clears the role's password, so nopass needs a passwordFile" {
        postgresql.authMode = lib.mkForce "md5";
        postgresql.roleRenames = [ { from = "old"; to = "nopass"; } ];
      };
    "a host rule without an address trips an assertion" =
      trips "type \"local\" takes no address, and every other type needs one" {
        postgresql.authRules = [ { role = "noaddr"; method = "trust"; } ];
      };
    "two rules for the same connection trip an assertion" =
      trips "two rules match the same connection" {
        postgresql.authRules = [ { role = "reporter"; address = "127.0.0.1/32"; method = "trust"; } ];
      };
    "a database another module also declares trips an assertion" =
      trips "already declared by another module" {
        services.postgresql.ensureDatabases = [ "reports" ];
      };
    "pg_hba is the admin rule, then authRules, then scram as scram-sha-256" =
      fixture.config.services.postgresql.authentication == ''
        local all postgres peer map=postgres
        host all reporter 127.0.0.1/32 scram-sha-256
        local demo demo peer
        local all all scram-sha-256
        host all all ::1/128 scram-sha-256
        host all all 127.0.0.1/32 scram-sha-256
      '';
    "postgresql-rename is absent without renames" =
      !(units fixture.config ? postgresql-rename);
    "postgresql-rename exists with a database rename" =
      units (extended { postgresql.renames = [ { from = "old"; to = "new"; } ]; }) ? postgresql-rename;
    "postgresql-rename exists with a role rename" =
      units (extended { postgresql.roleRenames = [ { from = "old"; to = "new"; } ]; }) ? postgresql-rename;
    "postgresql-ensure exists with ensure entries" =
      units fixture.config ? postgresql-ensure;
    "postgresql-ensure is absent without ensure entries" =
      !(units (extended { postgresql.ensure = lib.mkForce [ ]; }) ? postgresql-ensure);
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "postgresql-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
