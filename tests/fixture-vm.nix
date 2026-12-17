{ pkgs, fixture, modules, specialArgs }:

let
  # host.nix hands its module list to nixosSystem; this nixosSystem hands it back.
  host = import ./fixture/host.nix {
    nixpkgs.lib.nixosSystem = args: args;
    inherit (pkgs) system;
    inherit modules specialArgs;
  };
in
pkgs.testers.runNixOSTest {
  name = "fixture";
  node = {
    inherit (host) specialArgs;
    pkgsReadOnly = false;
  };
  nodes.box = {
    imports = host.modules ++ fixture.options.virtualisation.vmVariant.definitions;
    environment.systemPackages = [ pkgs.curl ];
    systemd.tmpfiles.rules = [
      "d /run/secrets 0700 root root -"
      "f /run/secrets/reporter-db-password 0600 root root - vmtest"
    ];
  };
  testScript = { nodes, ... }:
    let
      port = (builtins.head nodes.box.services.nginx.virtualHosts."demo.example.org".listen).port;
    in
    ''
      box.wait_for_unit("postgresql-ensure.service")
      box.wait_for_unit("demo.service")
      box.wait_for_unit("nginx.service")
      box.wait_for_open_port(3000)
      box.wait_for_open_port(${toString port})

      with subtest("nginx serves the managed app's row from the database it reaches with its passwordFile"):
          out = box.succeed("curl -sS -H 'Host: demo.example.org' http://127.0.0.1:${toString port}/")
          assert out == "demo demo\n", out
    '';
}
