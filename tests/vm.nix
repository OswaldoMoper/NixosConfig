{ pkgs, fixture }:

let
  inherit (pkgs) lib;

  vmOf = host: host.config.virtualisation.vmVariant;
  vm = vmOf fixture;
  noApps = vmOf (fixture.extendModules { modules = [ {
    webStack.nginx.apps = lib.mkForce [ ];
    webStack.profiles = lib.mkForce { DemoProfile = { }; };
  } ]; });

  portsOf = name: map (l: l.port) vm.services.nginx.virtualHosts.${name}.listen;
  install = vm.system.activationScripts.agenixInstall;
  chown = vm.system.activationScripts.agenixChown.text;
  has = text: lib.hasInfix text;

  cases = {
    "demo.example.org is served on portBase" = portsOf "demo.example.org" == [ 8080 ];
    "profile.example.org is served on portBase + 1" = portsOf "profile.example.org" == [ 8081 ];
    "old.example.org is served on portBase + 2" = portsOf "old.example.org" == [ 8082 ];
    "www.demo.example.org is served on portBase + 3" = portsOf "www.demo.example.org" == [ 8083 ];
    "www.profile.example.org is served on portBase + 4" = portsOf "www.profile.example.org" == [ 8084 ];
    "the firewall opens ssh and one port per vhost, nothing else" =
      lib.sort lib.lessThan vm.networking.firewall.allowedTCPPorts == [ 22 8080 8081 8082 8083 8084 ];
    "agenixInstall writes demo-env with its VM value" =
      has "printf '%s' 'DEMO_PGPASS=vmtest' > /run/agenix/demo-env\n" install;
    "agenixInstall writes demo-db-password with its VM value" =
      has "printf '%s' vmtest > /run/agenix/demo-db-password\n" install;
    "agenixInstall sets the mode of both files" =
      has "chmod 0400 /run/agenix/demo-env\n" install && has "chmod 0400 /run/agenix/demo-db-password\n" install;
    "agenixChown hands demo-db-password to postgres" = has "chown postgres:postgres /run/agenix/demo-db-password" chown;
    "agenixChown hands demo-env to root" = has "chown 0:0 /run/agenix/demo-env" chown;
    "the manager gets the VM password when the host serves apps" = vm.users.users.admin.initialPassword == "dev";
    "the manager gets no VM password when the host serves no apps" = noApps.users.users.admin.initialPassword == null;
  };

  report = lib.concatStrings (lib.mapAttrsToList (name: ok: "${if ok then "ok   " else "FAIL "} ${name}\n") cases);
in
pkgs.runCommand "vm-test" { inherit report; } ''
  printf '%s' "$report"
  if grep -q '^FAIL' <<< "$report"; then exit 1; fi
  touch "$out"
''
