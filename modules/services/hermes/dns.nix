{ lib, config, ... }:
let
  inherit (config.meta.services.hermes) host;
  server = config.meta.machines.${host};
in
{
  config.modules.dns.zones = lib.mkIf (host != null) {
    "zebre.us" = ''
      ; Hermes' website
      bot IN A ${server.staticIp4}
      bot IN AAAA ${server.staticIp6}
    '';
  };
}
