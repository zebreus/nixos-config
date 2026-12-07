{ lib, config, ... }:
let
  inherit (config.meta.services.homepage) host;
  server = config.meta.machines.${host};
in
{
  config.modules.dns.zones = lib.mkIf (host != null) {
    ${config.meta.infraDomain} = ''
      ; The homepage
      @ IN A ${server.staticIp4}
      @ IN AAAA ${server.staticIp6}
    '';
    ${config.meta.infraDomainDn42} = ''
      ; The homepage, at the mesh addresses
      @ IN A ${server.antibuildingIp4}
      @ IN AAAA ${server.antibuildingIp6}
    '';
  };
}
