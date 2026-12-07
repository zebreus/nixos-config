# One WireGuard interface, and one preshared key, for all the unmanaged
# machines. Their side is configured by hand, so the port and our address on it
# stay as they are. They don't speak babel, so their addresses are routed here.
{ config, lib, ... }:
let
  unmanagedMachines = lib.filter (machine: !machine.managed) (lib.attrValues config.meta.machines);
in
{
  config = lib.mkIf config.meta.self.vpnGateway.enable {
    age.secrets.shared_wireguard_psk = {
      owner = "systemd-network";
      group = "systemd-network";
    };

    networking.firewall.allowedUDPPorts = [ 51820 ];

    systemd.network = {
      netdevs."50-vpn-gateway" = {
        netdevConfig = {
          Kind = "wireguard";
          Name = "vpn-gateway";
          MTUBytes = "1420";
        };
        wireguardConfig = {
          PrivateKeyFile = config.age.secrets.wireguard_private_key.path;
          ListenPort = 51820;
        };
        wireguardPeers = map
          (machine: {
            PublicKey = machine.wireguardPublicKey;
            AllowedIPs = [ "${machine.antibuildingIp6}/128" "${machine.antibuildingIp4}/32" ];
            PresharedKeyFile = config.age.secrets.shared_wireguard_psk.path;
            PersistentKeepalive = 25;
          })
          unmanagedMachines;
      };
      networks.vpn-gateway = {
        matchConfig.Name = "vpn-gateway";
        address = [ "fe80::1922:3932:1029:1111/128" ];
        routes = lib.concatMap
          (machine: [
            { Destination = "${machine.antibuildingIp6}/128"; }
            { Destination = "${machine.antibuildingIp4}/32"; }
          ])
          unmanagedMachines;
      };
    };

    services.bird.config = ''
      protocol static unmanaged_v6 {
          ${lib.concatMapStrings (machine: ''route ${machine.antibuildingIp6}/128 via "vpn-gateway"; '') unmanagedMachines}
          ipv6 {
              import all;
          };
      }
      protocol static unmanaged_v4 {
          ${lib.concatMapStrings (machine: ''route ${machine.antibuildingIp4}/32 via "vpn-gateway"; '') unmanagedMachines}
          ipv4 {
              import all;
          };
      }
    '';
  };
}
