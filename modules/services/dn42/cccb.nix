# The CCCB exchange: a box at the club bridges the exchange LAN into a GRETAP
# over WireGuard, so the router sits on the LAN like the other members and
# peers there directly. The box is a Debian container set up by hand, see
# /etc/systemd/network on root@172.23.42.84.
{ lib, config, ... }:
let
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
      # pasta forwards the container's bird from port 179 to 30179, which is
      # the port the firewall sees (../../helpers/isocon).
      interfaces.cccb.allowedTCPPorts = [ 30179 ];
      extraInputRules = ''
        iifname "cccb_wg" meta l4proto gre accept
      '';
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
        # Without path MTU discovery, frames that don't fit through the
        # WireGuard tunnel get fragmented, so the LAN keeps its MTU of 1500.
        "50-cccb" = {
          netdevConfig = {
            Kind = "gretap";
            Name = "cccb";
            MTUBytes = "1500";
          };
          tunnelConfig = {
            Local = "169.254.55.2";
            Remote = "169.254.55.1";
            DiscoverPathMTU = false;
            IgnoreDontFragment = true;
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
  };
}
