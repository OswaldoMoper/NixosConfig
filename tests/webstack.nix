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

  cfg = fixture.config;
  unit = cfg.systemd.services;
  vhost = cfg.services.nginx.virtualHosts;
  demoApp = lib.findFirst (a: a.name == "demo") null cfg.webStack.nginx.apps;
  redirectTo = target: v: v.enableACME && v.forceSSL && v.locations."/".return == "301 ${target}$request_uri";
  profileUmaskOver = (fixture.extendModules { modules = [
    { systemd.services.demoprofile-web.serviceConfig.UMask = "0022"; }
  ]; }).config.systemd.services.demoprofile-web.serviceConfig.UMask;
  tunnelled = useNginx: (fixture.extendModules { modules = [ {
    webStack.tunnel = {
      enable = true;
      inherit useNginx;
      apps = [ { name = "tun"; domain = "tun.example.org"; port = 3200; package = pkgs.hello; } ];
      ssh = { enable = true; domain = "shell.example.org"; };
    };
  } ]; }).config;
  ingress = useNginx: (tunnelled useNginx).services.cloudflared.tunnels.main.ingress;
  # A provisioned database, one that is not, and a secret without a vmValue.
  bridged = (fixture.extendModules { modules = [
    (app "15" {
      database = { name = "extra15"; user = "extra15"; };
      secrets.extra15-env.file = pkgs.writeText "extra15-env.age" "not a secret";
    })
    (app "16" { database = { name = "extra16"; user = "extra16"; provision = false; }; })
  ]; }).config;
  ensured = map (e: e.database) bridged.postgresql.ensure;
  # webStack with none of the modules it writes into: no postgresql, watcher, vm nor agenix.
  alone = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    system = pkgs.stdenv.hostPlatform.system;
    modules = [
      ../nixosModules/webstack.nix
      {
        boot.isContainer = true;
        networking.hostName = "alone";
        system.stateVersion = "25.05";
        users.users.admin.isNormalUser = true;
        webStack = {
          enable = true;
          email = "admin@example.org";
          nginx = {
            enable = true;
            redirects."old.example.org" = "https://alone.example.org";
            apps = [ {
              name = "alone";
              domain = "alone.example.org";
              aliases = [ "alone.example.net" ];
              port = 3000;
              package = pkgs.hello;
              secrets.alone-env = { file = pkgs.writeText "alone-env.age" "not a secret"; vmValue = "x"; };
            } ];
          };
        };
      }
    ];
  };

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

    "the managed app runs its wrapped binary from its package" =
      unit.demo.serviceConfig.ExecStart == "${demoApp.package}/bin/demo-wrapped";
    "the managed app runs as the manager" =
      unit.demo.serviceConfig.User == "admin";
    "an app with a database starts after postgresql" =
      lib.elem "postgresql.service" unit.demo.after;
    "an app with a database wants postgresql" =
      unit.demo.wants == [ "postgresql.service" ];
    "the managed app reads its environment file" =
      unit.demo.serviceConfig.EnvironmentFile == "/run/agenix/demo-env";
    "the managed app runs in its workDir" =
      unit.demo.serviceConfig.WorkingDirectory == "/var/lib/demo";
    "the managed app is not stopped before a switch starts it" =
      unit.demo.stopIfChanged == false;
    "the managed app's vhost gets ACME and forces TLS" =
      vhost."demo.example.org".enableACME && vhost."demo.example.org".forceSSL;
    "the managed app's alias is a server alias" =
      vhost."demo.example.org".serverAliases == [ "demo.example.net" ];
    "the default app's vhost is the default server" =
      vhost."demo.example.org".default;
    "only the default app's vhost is the default server" =
      lib.attrNames (lib.filterAttrs (_: v: v.default) vhost) == [ "demo.example.org" ];
    "an app redirect answers 301 to the app over TLS" =
      redirectTo "https://demo.example.org" vhost."www.demo.example.org";
    "a nginx redirect answers 301 to its target over TLS" =
      redirectTo "https://demo.example.org" vhost."old.example.org";
    "behindCloudflare trusts Cloudflare's ranges for the real address" =
      lib.hasInfix "set_real_ip_from 173.245.48.0/20;" cfg.services.nginx.appendHttpConfig
      && lib.hasInfix "set_real_ip_from 2400:cb00::/32;" cfg.services.nginx.appendHttpConfig
      && lib.hasInfix "real_ip_header CF-Connecting-IP;" cfg.services.nginx.appendHttpConfig;
    "the profile app's alias goes onto its own vhost" =
      vhost."profile.example.org".serverAliases == [ "profile.example.net" ];
    "the profile app's redirect answers 301 to it" =
      redirectTo "https://profile.example.org" vhost."www.profile.example.org";
    "the profile app's unit takes its umask" =
      unit.demoprofile-web.serviceConfig.UMask == "0027";
    "the profile app's umask wins over a plain definition" =
      profileUmaskOver == "0027";
    "the profile app's unit is not stopped before a switch starts it" =
      unit.demoprofile-web.stopIfChanged == false;
    "a tunnel app without nginx goes straight to its port" =
      (ingress false)."tun.example.org" == "http://127.0.0.1:3200";
    "a tunnel app through nginx goes to its vhost" =
      (ingress true)."tun.example.org" == "http://tun.example.org";
    "the tunnel's remote shell goes to its port" =
      (ingress false)."shell.example.org" == "ssh://localhost:22";
    "a tunnel app's vhost through nginx has no ACME" =
      !(tunnelled true).services.nginx.virtualHosts."tun.example.org".enableACME;
    "an app database with provision is added to postgresql.ensure" =
      lib.elem { database = "demo"; role = "demo"; owner = true; passwordFile = "/run/agenix/demo-db-password"; }
        (map (e: { inherit (e) database role owner passwordFile; }) cfg.postgresql.ensure);
    "only the provisioned app databases are added to postgresql.ensure" =
      lib.elem "extra15" ensured && !(lib.elem "extra16" ensured);
    "watcher.sites gains each nginx app's domain, aliases and redirects and each nginx redirect" =
      lib.sort lib.lessThan (lib.attrNames cfg.watcher.sites) == [
        "demo.example.net" "demo.example.org" "mirror.example.com" "old.example.org"
        "profile.example.net" "profile.example.org" "status.example.net"
        "www.demo.example.org" "www.profile.example.org"
      ];
    "a tunnel app is not added to watcher.sites" =
      !((tunnelled true).watcher.sites ? "tun.example.org")
      && !((tunnelled true).watcher.sites ? "shell.example.org");
    "each vmValue goes to vm.secretValues and nothing else does" =
      bridged.vm.secretValues == { demo-env = "DEMO_PGPASS=vmtest"; demo-db-password = "vmtest"; };
    "an app secret reaches age.secrets with its file and owner and without vmValue" =
      lib.hasSuffix "-demo-db-password.age" (toString cfg.age.secrets.demo-db-password.file)
      && cfg.age.secrets.demo-db-password.owner == "postgres"
      && !(cfg.age.secrets.demo-db-password ? vmValue)
      && lib.hasSuffix "-extra15-env.age" (toString bridged.age.secrets.extra15-env.file);
    "webStack evaluates without postgresql, watcher, vm and agenix" =
      (builtins.tryEval (builtins.unsafeDiscardStringContext alone.config.system.build.toplevel.drvPath)).success;
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "webstack-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
