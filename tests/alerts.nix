# Extends the fixture host with the least that trips each assertion of alerts
# and sentinel, and checks what alerts.mailCommand makes of passwordFile.
{ pkgs, fixture }:

let
  inherit (pkgs) lib;

  failed = host: map (a: a.message) (lib.filter (a: !a.assertion) host.config.assertions);
  trips = text: module:
    let r = builtins.tryEval (lib.any (lib.hasInfix text) (failed (fixture.extendModules { modules = [ module ]; })));
    in r.success && r.value;

  mailWith = module: (fixture.extendModules { modules = [ module ]; }).config.alerts.mailCommand "echo Subject: x";
  withPassword = mailWith { };
  withoutPassword = mailWith { alerts.passwordFile = lib.mkForce null; };

  cases = {
    "the fixture trips no alerts or sentinel assertion" =
      lib.filter (m: lib.hasPrefix "alerts." m || lib.hasPrefix "sentinel " m) (failed fixture) == [ ];
    "a passwordFile without recipientsFile trips an assertion" =
      trips "alerts.passwordFile is only read with alerts.recipientsFile" {
        alerts.recipientsFile = lib.mkForce null;
      };
    "sentinel without recipientsFile trips an assertion" =
      trips "so alerts.recipientsFile has to be set" {
        alerts = { recipientsFile = lib.mkForce null; passwordFile = lib.mkForce null; };
      };
    "mailCommand with passwordFile reads the password from that path" =
      lib.hasInfix "--passwordeval='" withPassword
      && lib.hasSuffix "/bin/cat /run/secrets/alert-smtp-password'" withPassword;
    "mailCommand without passwordFile has no passwordeval" =
      !(lib.hasInfix "--passwordeval" withoutPassword);
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "alerts-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
