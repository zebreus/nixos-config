# The gateway for the unmanaged machines: one WireGuard interface,
# antibuilding99, with a peer for each of them, whose routes babel hands to
# the rest of the mesh.
{ config, lib, ... }:
let
  unmanagedMachines = builtins.filter (machine: !machine.managed) config.meta.others;
in
{
  config = lib.mkIf config.meta.self.vpn.gateway {
    age.secrets.shared_wireguard_psk = {
      owner = "systemd-network";
      group = "systemd-network";
      mode = "0444";
    };


    networking = {
      # Open firewall port for WireGuard.
      firewall.allowedUDPPorts = [ 51820 ];

      # Enable systemd networkd
      useNetworkd = true;

      # Prevent networkmanager from doing weird stuff with the wireguard interface.
      networkmanager = lib.mkIf config.networking.networkmanager.enable {
        unmanaged = [ "antibuilding99" ];
      };
    };
    services.bird.config = lib.mkMerge (builtins.map
      (machine: ''
        protocol static antibuilding99_${builtins.toString machine.address} {
            route ${machine.antibuildingIp6}/128 via "antibuilding99";
            ipv6 {
                import all;
            };
        }
      '')
      unmanagedMachines);

    systemd.network = {
      netdevs."50-antibuilding-external" = {
        netdevConfig = {
          Kind = "wireguard";
          Name = "antibuilding99";
          MTUBytes = "1420";
        };
        wireguardConfig = {
          PrivateKeyFile = config.age.secrets.wireguard_private_key.path;
          ListenPort = 51820;
        };
        wireguardPeers = builtins.map
          (machine: {
            PublicKey = machine.wireguardPublicKey;
            AllowedIPs = [ "${machine.antibuildingIp6}/128" ];
            PresharedKeyFile = config.age.secrets.shared_wireguard_psk.path;
            PersistentKeepalive = 25;
          })
          unmanagedMachines;
      };

      networks.antibuilding99 = {
        matchConfig.Name = "antibuilding99";
        address = [ "fe80::1922:3932:1029:1111/128" ];
        routes = builtins.map
          (machine: {
            Destination = "${machine.antibuildingIp6}/128";
          })
          unmanagedMachines;
        networkConfig = {
          IPv4Forwarding = true;
          IPv6Forwarding = true;
        };
      };
    };
  };
}
