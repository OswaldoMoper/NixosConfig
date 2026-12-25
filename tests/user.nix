# Evaluates the user module on a minimal system with home-manager, and checks
# its msmtp assertions and the groups it gives a user.
{ pkgs, nixpkgs, inputs }:

let
  inherit (pkgs) lib;

  base = nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      ../nixosModules/user.nix
      inputs.home-manager.nixosModules.home-manager
      {
        boot.isContainer = true;
        networking.hostName = "user";
        system.stateVersion = "25.05";
        myUsers.ana = {
          enable = true;
          email = "ana@example.org";
          native.extraGroups = [ "dialout" "plugdev" ];
          home = {
            enable = true;
            msmtp = { enable = true; passwordFile = "/run/agenix/ana-mail"; };
          };
        };
      }
    ];
  };

  failed = host: map (a: a.message) (lib.filter (a: !a.assertion) host.config.assertions);
  trips = text: module:
    let r = builtins.tryEval (lib.any (lib.hasInfix text) (failed (base.extendModules { modules = [ module ]; })));
    in r.success && r.value;

  cases = {
    "msmtp with a passwordFile and no configFile trips no myUsers assertion" =
      lib.filter (lib.hasPrefix "myUsers") (failed base) == [ ];
    "msmtp without a passwordFile nor a configFile trips an assertion" =
      trips "myUsers.ana.home.msmtp is enabled but passwordFile is empty."
        { myUsers.ana.home.msmtp.passwordFile = lib.mkForce ""; };
    "msmtp with both a configFile and a passwordFile trips an assertion" =
      trips "myUsers.ana.home.msmtp sets configFile, which supplies the whole msmtprc, so passwordFile would be ignored."
        { myUsers.ana.home.msmtp.configFile = "/run/agenix/ana-msmtprc"; };
    "a user's groups are baseGroups and native.extraGroups together" =
      lib.sort lib.lessThan base.config.users.users.ana.extraGroups
      == [ "audio" "dialout" "networkmanager" "plugdev" "video" "wheel" ];
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "user-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
