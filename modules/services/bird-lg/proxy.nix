# The bird-lg proxy: answers the frontend's queries from this machine's bird,
# on the mesh only to the frontend's host.
{ config, lib, ... }:
let
  # bird-lg is exactlyOne, so the service always names exactly one host.
  lgServer = config.meta.machines.${config.meta.services.bird-lg.host};
in
{
  networking.firewall.interfaces = lib.genAttrs (map (machine: machine.vpn.interface) config.meta.self.vpn.peers) (_: {
    allowedTCPPorts = [ 18000 ];
  });

  services.bird-lg.proxy = {
    enable = true;
    birdSocket = "/var/run/bird/bird.ctl";
    listenAddresses = "0.0.0.0:18000";
    allowedIPs = [ lgServer.antibuildingIp6 ];
  };
}
