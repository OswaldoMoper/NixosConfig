# A host that is not deployed anywhere, built from the same modules as the
# flake's hosts, with every module it can turn on turned on. Names and
# addresses come from the documentation ranges (RFC 2606, RFC 5737).
{ nixpkgs, system, modules, specialArgs }:

nixpkgs.lib.nixosSystem {
  inherit system specialArgs;
  modules = modules ++ [
    ./cattle-server.nix
    ({ config, pkgs, self, ... }:
      let
        secret = name: pkgs.writeText "${name}.age" "not a secret";
        apps = [
          {
            name = "demo";
            domain = "demo.example.org";
            aliases = [ "demo.example.net" ];
            redirects = [ "www.demo.example.org" ];
            port = 3000;
            default = true;
            package = pkgs.writeShellScriptBin "demo-wrapped" "exit 0";
            environment = {
              PGHOST = "127.0.0.1";
              PGDATABASE = "demo";
              PGUSER = "demo";
            };
            environmentFile = config.age.secrets.demo-env.path;
            workDir = "/var/lib/demo";
            directories = [
              "d /var/lib/demo 0750 admin users -"
              "d /var/lib/demo/uploads 0750 admin users -"
            ];
            umask = "0007";
            secrets = {
              demo-env = {
                file = secret "demo-env";
                vmValue = "DEMO_PGPASS=vmtest";
              };
              demo-db-password = {
                file = secret "demo-db-password";
                owner = "postgres";
                vmValue = "vmtest";
              };
            };
            database = {
              name = "demo";
              user = "demo";
              passwordFile = config.age.secrets.demo-db-password.path;
            };
            rateLimit = {
              login = {
                kind = "login";
                paths = [ "/login" ];
                methods = [ "POST" ];
              };
              mail = {
                kind = "mail";
                paths = [ "/signup" "/password-reset" ];
                methods = [ "POST" ];
                exempt = [ "198.51.100.0/24" ];
              };
            };
          }
          {
            kind = "profile";
            name = "DemoProfile";
            unit = "demoprofile-web";
            domain = "profile.example.org";
            aliases = [ "profile.example.net" ];
            redirects = [ "www.profile.example.org" ];
            port = 3001;
            umask = "0027";
            profile = {
              attr = "demoprofile";
              module = ./demo-profile.nix;
              settings.mode = "production";
            };
          }
        ];
        stub = name: pkgs.writeShellScriptBin name "exit 0";
      in
      {
        imports = self.lib.appModules apps;

        networking.hostName = "fixture";
        fileSystems."/" = { device = "/dev/disk/by-label/nixos"; fsType = "ext4"; };
        boot.loader.grub.device = "nodev";

        users.users.admin.isNormalUser = true;

        webStack = {
          enable = true;
          email = "admin@example.org";
          nginx = {
            enable = true;
            inherit apps;
            behindCloudflare = true;
            redirects."old.example.org" = "https://demo.example.org";
          };
        };

        postgresql = {
          enable = true;
          authMode = "scram";
          ensure = [
            { database = "reports"; role = "reporter"; passwordFile = "/run/secrets/reporter-db-password"; }
          ];
          authRules = [
            { role = "reporter"; address = "127.0.0.1/32"; method = "scram-sha-256"; }
            { type = "local"; database = "demo"; role = "demo"; method = "peer"; }
          ];
        };

        alerts = {
          recipientsFile = "/run/secrets/alert-recipients";
          passwordFile = "/run/secrets/alert-smtp-password";
        };

        watcher = {
          enable = true;
          hostAddresses = [ "203.0.113.10" ];
          controls = [ "https://example.com" ];
          sites."status.example.net".proxied = true;
          sites."mirror.example.com" = {
            addresses = [ "203.0.113.20" ];
            machineAddress = "203.0.113.20";
          };
        };

        sentinel = {
          enable = true;
          versioned = [ "/home/*/.vscode-server/code-*" ];
        };

        deployment.fixture = {
          hostname = "203.0.113.10";
          checks = [ "fixture" ];
          appInputs = [ "demo" ];
          backup = {
            package = stub "cattleServer";
            app = "demo";
            config = "/run/secrets/cattleServer";
          };
          schema = {
            package = stub "demo-schema";
            user = "admin";
          };
          census = {
            rowsIn = [ "account" ];
            files = [ "/var/lib/demo/uploads" ];
          };
          profiles.system = {
            sshUser = "admin";
            path = stub "activate";
          };
        };
      })
  ];
}
