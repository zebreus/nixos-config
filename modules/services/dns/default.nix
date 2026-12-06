# The DNS module: the option every service writes its zones into, and the zones
# we are authoritative for (./dns.nix) plus the knot server that serves them
# (./knot.nix).
{ lib, config, ... }:
{
  imports = [
    ./dns.nix
    ./knot.nix
  ];
  options = {
    modules.dns.zones = lib.mkOption {
      default = { };
      description = "DNS zones";
      type = with lib.types; attrsOf (lines);
      example = {
        "antibuild.ing" = ''
          @ IN A 1.1.1.1
        '';
        "zeb.rs" = ''
          @ IN A 1.1.1.1
        '';
      };
    };
    modules.dns.mainDomain = lib.mkOption {
      default = config.meta.domain;
      description = "The main domain for internal services. Used for stuff like nameservers.";
      type = lib.types.str;
    };
  };
}
