# Extends the fixture host with the least that trips each of webStack's
# assertions, and checks that it fails and says what it should.
{ pkgs, fixture }:

let
  inherit (pkgs) lib;

  failed = host: map (a: a.message) (lib.filter (a: !a.assertion) host.config.assertions);
  trips = text: module:
    let r = builtins.tryEval (lib.any (lib.hasInfix text) (failed (fixture.extendModules { modules = [ module ]; })));
    in r.success && r.value;

  app = n: extra: {
    webStack.nginx.apps = [ ({
      name = "extra${n}";
      domain = "extra${n}.example.org";
      port = 3100 + lib.toInt n;
      package = pkgs.hello;
    } // extra) ];
  };
  # The fixture's profile app still reads its entry in webStack.profiles.
  noApps = {
    webStack.nginx.apps = lib.mkForce [ ];
    webStack.profiles = lib.mkForce { DemoProfile = { }; };
  };
  tunnelWith = ssh: { webStack.tunnel = { enable = true; inherit ssh; }; };
  route = { paths = [ "/a" ]; methods = [ "POST" ]; kind = "login"; };

  cases = {
    "the fixture trips no webStack assertion" =
      lib.filter (lib.hasPrefix "webStack") (failed fixture) == [ ];
    "an empty email trips an assertion" =
      trips "requires a valid email" { webStack.email = lib.mkForce ""; };
    "a database with postgresql disabled trips an assertion" =
      trips "postgresql.enable is false" { postgresql.enable = lib.mkForce false; };
    "umask on a profile app without a unit trips an assertion" =
      trips "NoUnit sets `umask`" (app "1" {
        kind = "profile";
        name = "NoUnit";
        umask = "0027";
        profile = { attr = "nounit"; module = ./fixture/demo-profile.nix; };
      });
    "a database that nothing provisions trips an assertion" =
      trips "declares a database that nothing provisions" (app "2" {
        database = { name = "nowhere"; user = "demo"; provision = false; };
      });
    "a role that nothing provisions trips an assertion" =
      trips "declares a role that nothing provisions" (app "3" {
        database = { name = "demo"; user = "nobody"; provision = false; };
      });
    "a managed app without a package trips an assertion" =
      trips "needs a 'package'" (app "4" { package = null; });
    "no apps and no remote shell trips an assertion" =
      trips "requires at least one app or SSH" noApps;
    "a tunnel without apps trips an assertion" =
      trips "Cloudflare Tunnel is enabled but no apps" { webStack.tunnel.enable = true; };
    "nginx without apps trips an assertion" =
      trips "Nginx stack is enabled but no apps" noApps;
    "the remote shell without the tunnel trips an assertion" =
      trips "`tunnel.enable` is disabled" {
        webStack.tunnel.ssh = { enable = true; domain = "ssh.example.org"; };
      };
    "the remote shell without a domain trips an assertion" =
      trips "`tunnel.ssh.domain` is void" (tunnelWith { enable = true; });
    "two apps on one port trip an assertion" =
      trips "must have unique port" (app "5" { port = 3000; });
    "an app on the remote shell's port trips an assertion" =
      trips "must have unique port" {
        imports = [
          (app "6" { port = 22; })
          (tunnelWith { enable = true; domain = "ssh.example.org"; })
        ];
      };
    "a rateLimit route without a leading slash trips an assertion" =
      trips "must start with '/'" (app "7" { rateLimit.bad = route // { paths = [ "login" ]; }; });
    "a route in two rateLimit entries trips an assertion" =
      trips "can belong to only one" (app "8" { rateLimit = { one = route; two = route; }; });
    "a rateLimit name with a space trips an assertion" =
      trips "may hold only letters" (app "9" { rateLimit."bad name" = route; });
    "two apps with default trip an assertion" =
      trips "at most one app can set 'default = true'" (app "10" { default = true; });
    "an app domain equal to another app's domain trips an assertion" =
      trips "must have a unique domain" (app "11" { domain = "demo.example.org"; });
    "an alias equal to a domain trips an assertion" =
      trips "must have a unique domain" (app "12" { aliases = [ "demo.example.org" ]; });
    "a domain equal to a redirect trips an assertion" =
      trips "must have a unique domain" (app "13" { domain = "old.example.org"; });
    "the tunnel's remote shell domain equal to an app domain trips an assertion" =
      trips "must have a unique domain" (tunnelWith { enable = true; domain = "demo.example.org"; });
    "two apps with one name trip an assertion" =
      trips "must have a unique name" (app "14" { name = "demo"; });
    "a virtual host listening twice on one address trips an assertion" =
      trips "dup.example.org listens on the same" {
        services.nginx.virtualHosts."dup.example.org".listen = [
          { addr = "0.0.0.0"; port = 80; }
          { addr = "0.0.0.0"; port = 80; }
        ];
      };
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "webstack-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
