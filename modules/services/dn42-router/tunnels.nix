# A WireGuard tunnel for every enabled peering that isn't on the CCCB exchange.
# The container's bird peers over it (./default.nix).
{ lib, config, ... }:
let
  peerings = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) (import ./peerings.nix);
  forEachPeering = f: lib.mkMerge (lib.mapAttrsToList f peerings);
in
{
  config = lib.mkIf config.meta.self.dn42Router.enable {
    age.secrets = forEachPeering (networkName: peering: {
      ${networkName} = {
        name = "${networkName}_dn42";
        owner = "systemd-network";
        group = "systemd-network";
      };
      "${networkName}_psk" = lib.mkIf (peering.presharedKey or false) {
        name = "${networkName}_psk_dn42";
        owner = "systemd-network";
        group = "systemd-network";
      };
    });

    networking.firewall = forEachPeering (networkName: peering: lib.mkMerge [
      {
        # pasta forwards the container's bird from port 179 to 30179, which is
        # the port the firewall sees (../../helpers/isocon).
        interfaces.${networkName}.allowedTCPPorts = [ 30179 ];
      }
      (lib.mkIf (peering ? publicWireguardPort) {
        allowedUDPPorts = [ (lib.toInt peering.publicWireguardPort) ];
      })
    ]);

    systemd.network = forEachPeering (networkName: peering: {
      netdevs."50-${networkName}" = {
        netdevConfig = {
          Kind = "wireguard";
          Name = networkName;
          MTUBytes = "1420";
        };
        wireguardConfig = lib.mkMerge [
          {
            PrivateKeyFile = config.age.secrets.${networkName}.path;
          }
          (lib.mkIf (peering ? publicWireguardPort) {
            ListenPort = lib.toInt peering.publicWireguardPort;
          })
        ];
        wireguardPeers = [
          (lib.mkMerge [
            {
              PublicKey = peering.publicWireguardKey;
              AllowedIPs = [ "::/0" "0.0.0.0/0" ];
              PersistentKeepalive = 25;
            }
            (lib.mkIf (peering ? publicWireguardEndpoint) {
              Endpoint = peering.publicWireguardEndpoint;
            })
            (lib.mkIf (peering.presharedKey or false) {
              PresharedKeyFile = config.age.secrets."${networkName}_psk".path;
            })
          ])
        ];
      };
      networks.${networkName} = {
        matchConfig.Name = networkName;
        address = [ "${peering.ownLinkLocal}/64" ];
        # The peer chooses its link-local address, so it may be outside our /64.
        routes = [{ Destination = "${peering.peerLinkLocal}/128"; }];
        networkConfig = {
          IPv4Forwarding = true;
          IPv6Forwarding = true;
          # dn42's routes are often asymmetric. The tunnel carries IPv4 without
          # an IPv4 address, so even the kernel's loose reverse path filter
          # drops IPv4 that comes in here while the route back goes through
          # another tunnel. The firewall's loose check covers it instead.
          IPv4ReversePathFilter = "no";
        };
      };
    });
  };
}
