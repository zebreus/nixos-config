{ config, lib, ... }:
let
  inherit (config.meta.services.nowhere) host baseDomain;
  server = config.meta.machines.${host};
in
{
  # On every machine, as the zone is served from the DNS servers, not from the
  # bridge's host.
  config.modules.dns.zones.${baseDomain} = lib.mkIf (host != null) ''
    ; The WebSocket-to-SSH bridge, on the machine running the service
    web.nowhere IN A ${server.staticIp4}
    web.nowhere IN AAAA ${server.staticIp6}
  '';
}
