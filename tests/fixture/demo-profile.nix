# Stands in for an app that ships its own module and owns its unit and vhost.
{ config, lib, pkgs, ... }:

let
  inherit (lib) mkOption mkEnableOption mkIf types;
  cfg = config.services.demoprofile.profile;
in
{
  options.services.demoprofile.profile = mkOption {
    default = { };
    type = types.submodule {
      options = {
        enable = mkEnableOption "the demo profile app";
        serverName = mkOption { type = types.str; };
        ports.backend = mkOption { type = types.port; };
        acmeEmail = mkOption { type = types.str; };
        mode = mkOption {
          type = types.enum [ "development" "production" ];
          default = "development";
        };
      };
    };
  };

  config = mkIf cfg.enable {
    systemd.services.demoprofile-web = {
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      environment = {
        PORT = toString cfg.ports.backend;
        MODE = cfg.mode;
      };
      serviceConfig = {
        DynamicUser = true;
        ExecStart = "${pkgs.writeShellScript "demoprofile-web" "exit 0"}";
      };
    };

    security.acme.certs.${cfg.serverName}.email = cfg.acmeEmail;

    services.nginx.virtualHosts.${cfg.serverName} = {
      enableACME = true;
      forceSSL = true;
      locations."/".proxyPass = "http://127.0.0.1:${toString cfg.ports.backend}";
    };
  };
}
