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

      def codes(method, path, n, addr="127.0.0.1"):
          return box.succeed(
              f"for i in $(seq {n}); do curl -s -o /dev/null -w '%{{http_code}}\\n' -X {method}"
              f" -H 'Host: demo.example.org' http://{addr}:${toString port}{path}; done"
          ).split()

      with subtest("a mail route answers 429 to the POST after rate plus burst 3"):
          got = codes("POST", "/signup", 6)
          assert got[:4] == ["501"] * 4 and got[4:] == ["429"] * 2, got

      with subtest("a GET to a POST-limited route is not counted once its POSTs are refused"):
          got = codes("GET", "/signup", 6)
          assert got == ["200"] * 6, got

      with subtest("an address in exempt is never limited"):
          box.succeed("ip addr add 198.51.100.7/32 dev lo")
          got = codes("POST", "/signup", 6, addr="198.51.100.7")
          assert got == ["501"] * 6, got

      with subtest("a stopped app is answered with 503 and the holding page, and 200 once started"):
          box.systemctl("stop demo.service")
          out = box.succeed("curl -s -i -H 'Host: demo.example.org' http://127.0.0.1:${toString port}/")
          assert out.startswith("HTTP/1.1 503"), out
          assert "Retry-After: 5" in out and "Back in a moment" in out, out
          box.systemctl("start demo.service")
          box.wait_for_open_port(3000)
          code = box.succeed("curl -s -o /dev/null -w '%{http_code}' -H 'Host: demo.example.org' http://127.0.0.1:${toString port}/")
          assert code == "200", code
    '';
}
