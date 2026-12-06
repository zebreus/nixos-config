{ lib, config, ... }:
let
  inherit (config.meta.services.homepage) host;
  server = config.meta.machines.${host};
in
{
  config.modules.dns.zones.${config.meta.domain} = lib.mkIf (host != null) ''
    ; The homepage
    @ IN A ${server.staticIp4}
    @ IN AAAA ${server.staticIp6}
  '';
}
