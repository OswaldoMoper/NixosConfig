# Declares the cattleServer options that watcher writes into.
{ lib, ... }: {
  options.services.cattleServer = {
    enable = lib.mkOption { type = lib.types.bool; default = false; };
    user = lib.mkOption { type = lib.types.str; default = "cattleserver"; };
    stateDir = lib.mkOption { type = lib.types.str; default = "/var/lib/cattleServer"; };
    settingsFile = lib.mkOption { type = lib.types.nullOr lib.types.str; default = null; };
    settings = lib.mkOption { type = lib.types.attrsOf lib.types.anything; default = { }; };
  };
}
