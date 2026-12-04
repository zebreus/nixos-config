# The CCCB exchange: a box at the club bridges the exchange LAN into a VXLAN
# over WireGuard, so the router sits on the LAN like the other members and
# peers there directly. The box is a Debian container set up by hand, see
# /etc/systemd/network on root@172.23.42.84.
{ lib, config, ... }:
let
  peerings = lib.filterAttrs (_: peering: peering.enable && peering ? neighbor) (import ./peerings.nix);
  listenPort = 42055;
in
{
  config = lib.mkIf config.meta.self.dn42.enable {
    age.secrets.cccb = {
      name = "cccb_dn42";
      owner = "systemd-network";
      group = "systemd-network";
    };

    networking.firewall = {
      allowedUDPPorts = [ listenPort ];
      interfaces = {
        cccb_wg.allowedUDPPorts = [ 4789 ];
        cccb.allowedTCPPorts = [ 179 ];
      };
    };

    systemd.network = {
      netdevs = {
        "50-cccb_wg" = {
          netdevConfig = {
            Kind = "wireguard";
            Name = "cccb_wg";
            MTUBytes = "1420";
          };
          wireguardConfig = {
            PrivateKeyFile = config.age.secrets.cccb.path;
            ListenPort = listenPort;
          };
          wireguardPeers = [{
            PublicKey = "O9a/SlI7Cy/kvycu10sUTDy9kURRxXa3/BFSoUn1RFE=";
            AllowedIPs = [ "169.254.55.1/32" ];
          }];
        };
        # Without a parent link the VXLAN can keep the LAN's MTU of 1500.
        # Senders of packets that don't fit through the tunnel get an ICMP
        # "too big" with its MTU of 1370 instead.
        "50-cccb" = {
          netdevConfig = {
            Kind = "vxlan";
            Name = "cccb";
            MTUBytes = "1500";
          };
          vxlanConfig = {
            VNI = 55;
            Local = "169.254.55.2";
            Remote = "169.254.55.1";
            DestinationPort = 4789;
            Independent = true;
          };
        };
      };
      networks = {
        cccb_wg = {
          matchConfig.Name = "cccb_wg";
          address = [ "169.254.55.2/30" ];
        };
        cccb = {
          matchConfig.Name = "cccb";
          address = [ "10.55.0.14/24" "2001:db8:55::14/64" ];
          networkConfig = {
            IPv6AcceptRA = false;
            IPv4Forwarding = true;
            IPv6Forwarding = true;
          };
        };
      };
    };

    services.bird.config = lib.mkMerge (lib.mapAttrsToList
      (name: peering: lib.mkAfter (if peering ? prefixes then ''
        protocol bgp ${name} {
            local as OWNAS;
            neighbor ${peering.neighbor} as ${peering.asNumber};

            ipv6 {
                table bgp6;
                next hop self on;
                import where ${lib.concatStringsSep " || " (lib.mapAttrsToList (origin: prefixes: "(net ~ [ ${lib.concatStringsSep ", " prefixes} ] && bgp_path.last = ${origin})") peering.prefixes)};
                export where net ~ OWNNETSETv6;
            };
        }
      '' else ''
        protocol bgp ${name} from dnpeers {
            neighbor ${peering.neighbor} as ${peering.asNumber};
        }
      ''))
      peerings);
  };
}
