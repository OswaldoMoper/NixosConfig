{
  description = "Oswaldo's Universal NixOS configuration";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixos-wsl.url = "github:nix-community/NixOS-WSL/release-26.11";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = inputs@ { self
                    , nixpkgs
                    , nixos-wsl
                    , home-manager
                    , deploy-rs
                    , agenix
                    , ... }:
  let
    system = "x86_64-linux";
    lib = nixpkgs.lib;
    myLib = import ./lib { inherit lib; };
    modules = [
        nixos-wsl.nixosModules.default
        home-manager.nixosModules.home-manager
        agenix.nixosModules.default
      ] ++ lib.attrValues (myLib.nixFilesIn ./nixosModules);
    hostDir = ./hosts;
    mkHost = hostName: nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = {
        inherit self inputs nixpkgs nixos-wsl;
      };
      modules = modules ++ [
        { networking.hostName = hostName; }
        (import (hostDir + "/${hostName}.nix"))
      ];
    };
    nixosConfigurations = lib.mapAttrs (name: _: mkHost name) (myLib.nixFilesIn hostDir);
    fixture = import ./tests/fixture/host.nix {
      inherit nixpkgs system modules;
      specialArgs = { inherit self inputs nixpkgs nixos-wsl; };
    };
  in {
    inherit nixosConfigurations;
    lib = myLib;
    deploy.nodes = myLib.mkDeployNodes nixosConfigurations;
    apps.${system} =
      myLib.mkPreDeployApps {
        inherit nixosConfigurations;
        pkgs = nixpkgs.legacyPackages.${system};
      }
      // myLib.mkVmApps {
        inherit nixosConfigurations;
        pkgs = nixpkgs.legacyPackages.${system};
      }
      // myLib.mkLocalRunApps {
        inherit nixosConfigurations;
        pkgs = nixpkgs.legacyPackages.${system};
      };
    checks.${system} = {
      hosts =
        (nixpkgs.legacyPackages.${system}).writeText "host-toplevels"
          (lib.concatMapStringsSep "\n"
            (name: "${name} ${
              builtins.unsafeDiscardStringContext
                nixosConfigurations.${name}.config.system.build.toplevel.drvPath
            }")
            (lib.attrNames nixosConfigurations));

      fixture =
        (nixpkgs.legacyPackages.${system}).writeText "fixture-toplevel"
          (builtins.unsafeDiscardStringContext fixture.config.system.build.toplevel.drvPath);

      fixture-apps =
        let
          pkgs = nixpkgs.legacyPackages.${system};
          nixosConfigurations = { inherit fixture; };
          apps =
            myLib.mkPreDeployApps {
              inherit pkgs nixosConfigurations;
              deployPkg = pkgs.writeShellScriptBin "deploy" "exit 0";
            }
            // myLib.mkVmApps { inherit pkgs nixosConfigurations; }
            // myLib.mkLocalRunApps { inherit pkgs nixosConfigurations; };
          profiles = lib.concatMapAttrs (
            node: n: lib.mapAttrs' (p: profile: lib.nameValuePair "node-${node}-${p}" profile.path) n.profiles
          ) (myLib.mkDeployNodes nixosConfigurations);
        in
        pkgs.linkFarm "fixture-apps" (lib.mapAttrs (_: app: app.program) apps // profiles);

      scripts =
        (nixpkgs.legacyPackages.${system}).runCommand "shellcheck-scripts"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash -e SC2029 ${./scripts}/*.sh
            touch "$out"
          '';

      deploy-gate =
        (nixpkgs.legacyPackages.${system}).runCommand "deploy-gate-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/deploy-gate.sh}
            bash ${./tests/deploy-gate.sh} ${./scripts/deploy-gate.sh}
            touch "$out"
          '';

      postgresql-rename =
        (nixpkgs.legacyPackages.${system}).runCommand "postgresql-rename-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/postgresql-rename.sh}
            bash ${./tests/postgresql-rename.sh} ${./scripts/postgresql-rename.sh}
            touch "$out"
          '';

      pins-guard =
        (nixpkgs.legacyPackages.${system}).runCommand "pins-guard-test"
          {
            nativeBuildInputs = with nixpkgs.legacyPackages.${system}; [
              git
              jq
              shellcheck
            ];
          }
          ''
            shellcheck -s bash ${./tests/pins-guard.sh}
            bash ${./tests/pins-guard.sh} ${./scripts/pins-guard.sh}
            touch "$out"
          '';

      access-guard =
        (nixpkgs.legacyPackages.${system}).runCommand "access-guard-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/access-guard.sh}
            bash ${./tests/access-guard.sh} ${./scripts/access-guard.sh}
            touch "$out"
          '';

      freshness-guard =
        (nixpkgs.legacyPackages.${system}).runCommand "freshness-guard-test"
          {
            nativeBuildInputs = with nixpkgs.legacyPackages.${system}; [
              git
              shellcheck
            ];
          }
          ''
            shellcheck -s bash ${./tests/freshness-guard.sh}
            bash ${./tests/freshness-guard.sh} ${./scripts/freshness-guard.sh}
            touch "$out"
          '';

      cache-guard =
        (nixpkgs.legacyPackages.${system}).runCommand "cache-guard-test"
          {
            nativeBuildInputs = with nixpkgs.legacyPackages.${system}; [
              shellcheck
              util-linux
            ];
          }
          ''
            shellcheck -s bash ${./tests/cache-guard.sh}
            bash ${./tests/cache-guard.sh} ${./scripts/cache-guard.sh}
            touch "$out"
          '';

      rebuild-gate =
        (nixpkgs.legacyPackages.${system}).runCommand "rebuild-gate-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/rebuild-gate.sh}
            bash ${./tests/rebuild-gate.sh} ${./scripts/rebuild-gate.sh}
            touch "$out"
          '';

      live-checks =
        (nixpkgs.legacyPackages.${system}).runCommand "live-checks-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/live-checks.sh}
            bash ${./tests/live-checks.sh} ${./scripts/live-checks.sh}
            touch "$out"
          '';

      sentinel =
        (nixpkgs.legacyPackages.${system}).runCommand "sentinel-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/sentinel.sh}
            bash ${./tests/sentinel.sh} ${./scripts/sentinel.sh}
            touch "$out"
          '';

      watch-alert =
        (nixpkgs.legacyPackages.${system}).runCommand "watch-alert-test"
          { nativeBuildInputs = [ (nixpkgs.legacyPackages.${system}).shellcheck ]; }
          ''
            shellcheck -s bash ${./tests/watch-alert.sh}
            bash ${./tests/watch-alert.sh} ${./scripts/watch-alert.sh}
            touch "$out"
          '';

      watcher = import ./tests/watcher.nix {
        inherit nixpkgs;
        pkgs = nixpkgs.legacyPackages.${system};
      };

      rate-limit = import ./tests/rate-limit.nix { pkgs = nixpkgs.legacyPackages.${system}; };

      webstack = import ./tests/webstack.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture;
      };

      alerts = import ./tests/alerts.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture;
      };

      postgresql = import ./tests/postgresql.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture;
      };

      vm = import ./tests/vm.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture;
      };

      deploy-lib = import ./tests/deploy-lib.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture myLib;
      };

      run-local = import ./tests/run-local.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture myLib;
      };

      modules-alone = import ./tests/modules-alone.nix {
        inherit nixpkgs inputs;
        pkgs = nixpkgs.legacyPackages.${system};
        modules = myLib.nixFilesIn ./nixosModules;
      };

      user = import ./tests/user.nix {
        inherit nixpkgs inputs;
        pkgs = nixpkgs.legacyPackages.${system};
      };
    };
    packages.${system} = {
      sentinel-vm-test = import ./tests/sentinel-vm.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        module = ./nixosModules/sentinel.nix;
      };
      postgresql-vm-test = import ./tests/postgresql-vm.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        module = ./nixosModules/postgresql.nix;
      };
      fixture-vm-test = import ./tests/fixture-vm.nix {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit fixture modules;
        specialArgs = { inherit self inputs nixpkgs nixos-wsl; };
      };
    };
    nixosModules = myLib.nixFilesIn ./nixosModules;
  };
}
