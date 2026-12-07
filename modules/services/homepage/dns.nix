{ lib, config, ... }:
let
  inherit (config.meta.services.homepage) host;
  server = config.meta.machines.${host};
in
{
  config.modules.dns.zones = lib.mkIf (host != null) {
    ${config.meta.domain} = ''
      ; The homepage
      @ IN A ${server.staticIp4}
      @ IN AAAA ${server.staticIp6}
    '';
    "antibuilding.dn42" = ''
      ; The homepage, at the mesh addresses
      @ IN A ${server.antibuildingIp4}
      @ IN AAAA ${server.antibuildingIp6}
    '';
  };
}
