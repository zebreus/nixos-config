# The CCCB exchange: a box at the club routes between the exchange LAN and a
# WireGuard tunnel to the router, so the router reaches the members there at
# their own addresses. The box has no exchange address itself: it routes
# 2001:db8:55::/64 to the LAN and our addresses back to us, and answers
# neighbor discovery for our address, which is the next hop of our routes.
# Packets to us that are only meant to go one hop, like the route server's BGP,
# get a second one there. The tunnel doesn't carry the next hops bird picks, so
# the box has a route for each member's prefixes as well. It is a Debian
# container set up by hand, see /etc/systemd/network on
# root@2001:678:560:23:f91a:309f:c7cd:1b8d.
{ lib, config, ... }:
let
  listenPort = 42055;

  # The addresses we exchange over the link: the exchange's own, where the
  # route server and the next hops are, and the prefixes we accept there, which
  # is what the members behind them send from.
  exchangeAddresses = [ "2001:db8:55::/64" ] ++ lib.concatMap
    (peering: lib.concatLists (lib.attrValues peering.prefixes))
    (lib.attrValues (lib.filterAttrs (_: peering: peering.enable && peering ? neighbors) (import ./peerings.nix)));
in
{
  config = lib.mkIf config.meta.self.dn42Router.enable {
    age.secrets.cccb = {
      name = "cccb_dn42";
      owner = "systemd-network";
      group = "systemd-network";
    };

    networking.firewall = {
      allowedUDPPorts = [ listenPort ];
      # pasta forwards the container's bird from port 179 to 30179, which is
      # the port the firewall sees (../../helpers/isocon).
      interfaces.cccb_wg.allowedTCPPorts = [ 30179 ];
    };

    systemd.network = {
      netdevs."50-cccb_wg" = {
        netdevConfig = {
          Kind = "wireguard";
          Name = "cccb_wg";
          MTUBytes = "1420";
        };
        wireguardConfig = {
          PrivateKeyFile = config.age.secrets.cccb.path;
          ListenPort = listenPort;
        };
        # WireGuard drops what arrives unless its source is allowed as well.
        wireguardPeers = [{
          PublicKey = "O9a/SlI7Cy/kvycu10sUTDy9kURRxXa3/BFSoUn1RFE=";
          AllowedIPs = exchangeAddresses;
        }];
      };
      networks.cccb_wg = {
        matchConfig.Name = "cccb_wg";
        address = [ "2001:db8:55::14/64" ];
        networkConfig = {
          IPv4Forwarding = true;
          IPv6Forwarding = true;
        };
      };
    };
  };
}
