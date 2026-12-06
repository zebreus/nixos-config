{ config, lib, ... }:
let
  cfg = config.meta.self.nowhere;
  inherit (config.meta.services.nowhere) host;
  server = config.meta.machines.${host};
  # The VPS the bridge leads to.
  vps4 = "45.13.237.176";
  vps6 = "2a0e:97c0:711:11b::1";
in
{
  config.modules.dns.zones.${cfg.baseDomain} = lib.mkIf cfg.enable ''
    ; nowhere, the VPS, and everything below it
    nowhere IN A ${vps4}
    nowhere IN AAAA ${vps6}
    *.nowhere IN A ${vps4}
    *.nowhere IN AAAA ${vps6}

    ; The WebSocket-to-SSH bridge, on the machine running the service
    web.nowhere IN A ${server.staticIp4}
    web.nowhere IN AAAA ${server.staticIp6}
  '';
}
