# A WireGuard tunnel to each of meta.self.vpn.peers, on the machines' mesh
# addresses, and the machines' names in /etc/hosts.
{ config, lib, pkgs, ... }:
let
  machines = lib.attrValues config.meta.machines;
  thisMachine = config.meta.self;

  networks = map
    (otherMachine: {
      name = otherMachine.vpn.interface;
      inherit otherMachine;
      thisPort = 51820 + otherMachine.address;
      thisAddress = "fe80::${toString otherMachine.address}:${toString thisMachine.address}";
      connectTo = if otherMachine.vpn.reachable then "${otherMachine.outsideFqdn}:${toString (51820 + thisMachine.address)}" else null;
      # WireGuard adds up to 80 bytes to each packet. Bigger ones get split
      # in two on their way, which made a tunnel 3-9 times slower.
      mtu = lib.min thisMachine.vpn.uplinkMtu otherMachine.vpn.uplinkMtu - 80;
    })
    config.meta.self.vpn.peers;
in
{
  config = {
    age.secrets.wireguard_private_key = {
      name = "${config.networking.hostName}_wireguard";
      owner = "systemd-network";
      group = "systemd-network";
    };

    environment.systemPackages = [
      pkgs.wireguard-tools
    ];

    networking = {
      firewall.allowedUDPPorts = map (network: network.thisPort) networks;

      # The machines' names, so they resolve without DNS, like the WireGuard
      # endpoints at boot.
      hosts = lib.zipAttrs (lib.concatMap
        (machine: [
          { ${machine.antibuildingIp6} = machine.fqdn; }
          { ${machine.antibuildingIp6} = machine.name; }
        ] ++ map (ip: { ${ip} = machine.outsideFqdn; }) (lib.filter (ip: ip != null) [ machine.staticIp4 machine.staticIp6 ]))
        machines);

      # Enable systemd networkd
      useNetworkd = true;

      # Prevent networkmanager from doing weird stuff with the wireguard interface.
      networkmanager = lib.mkIf config.networking.networkmanager.enable {
        unmanaged = (builtins.map (network: network.name) networks);
      };
    };

    systemd = lib.mkMerge ([{
      network = {
        wait-online.enable = false;
        wait-online.anyInterface = false;
        enable = true;
        config.networkConfig = {
          IPv4Forwarding = true;
          IPv6Forwarding = true;
          # The routes are bird's. networkd would remove them from a link
          # whenever it reconfigures it, until bird's next kernel scan.
          ManageForeignRoutes = false;
        };

        netdevs = {
          "50-antibuilding" = {
            enable = true;
            netdevConfig = {
              Kind = "dummy";
              Name = "antibuilding";
            };
          };
        };

        networks.antibuilding = {
          matchConfig.Name = "antibuilding";
          address = [ "${thisMachine.antibuildingIp6}/112" "${thisMachine.antibuildingIp4}/27" ];
        };
      };

      # nixpkgs restarts networkd when a .netdev file changes, because before
      # systemd 257 a reload didn't apply changed .netdev files. On start,
      # networkd replaces the peers of every WireGuard interface, which drops
      # all tunnels and the endpoints learned from peers without a static IP.
      # A reload only reapplies the .netdev files that changed.
      # TODO: Remove this once nixpkgs reloads for .netdev changes too (the rule
      # is from https://github.com/NixOS/nixpkgs/pull/249643), or if a reload
      # turns out not to apply some .netdev change.
      services.systemd-networkd = {
        restartTriggers = lib.mkForce [ config.environment.etc."systemd/networkd.conf".source ];
        reloadTriggers = map (name: config.environment.etc.${name}.source)
          (lib.filter (lib.hasSuffix ".netdev") (lib.attrNames config.environment.etc));
      };
    }]
    ++
    (builtins.map
      (network: {
        network = {
          netdevs = {
            "50-${network.name}" = {
              netdevConfig = {
                Kind = "wireguard";
                Name = network.name;
              };
              wireguardConfig = {
                PrivateKeyFile = config.age.secrets.wireguard_private_key.path;
                ListenPort = network.thisPort;
              };
              wireguardPeers = [
                (lib.mkMerge
                  ([{
                    PublicKey = network.otherMachine.wireguardPublicKey;
                    AllowedIPs = [ "::/0" "0.0.0.0/0" ];
                    PersistentKeepalive = 25;
                  }
                    (lib.mkIf (network.connectTo != null) {
                      Endpoint = network.connectTo;
                    })]))
              ];
            };
          };
          networks.${network.name} = {
            matchConfig.Name = "${network.name}";
            # Here and not in the .netdev, as networkd only applies the
            # .netdev's MTU when it creates the interface.
            linkConfig.MTUBytes = toString network.mtu;
            # The other end, fe80::<this>:<other>, is in the /64 as well.
            address = [ "${network.thisAddress}/64" ];
            networkConfig = {
              IPv4Forwarding = true;
              IPv6Forwarding = true;
            };
          };
        };
        services."wireguard-refresh-endpoint-for-${network.name}" = lib.mkIf (network.connectTo != null) {
          enable = true;
          description = "WireGuard Endpoint refresh service";
          requires = [ "systemd-networkd.service" ];
          wants = [ "network-online.target" ];
          after = [ "systemd-networkd.service" "network-online.target" ];
          wantedBy = [ "systemd-networkd.service" ];
          environment.DEVICE = network.name;
          environment.WG_ENDPOINT_RESOLUTION_RETRIES = "infinity";
          path = with pkgs; [ iproute2 wireguard-tools ];

          serviceConfig = {
            Type = "simple"; # re-executes 'wg' indefinitely
            # Note that `Type = "oneshot"` services with `RemainAfterExit = true`
            # cannot be used with systemd timers (see `man systemd.timer`),
            # which is why `simple` with a loop is the best choice here.
            # It also makes starting and stopping easiest.
            #
            # Restart if the service exits (e.g. when wireguard gives up after "Name or service not known" dns failures):
            Restart = "always";
            RestartSec = 60;
          };
          unitConfig = {
            StartLimitIntervalSec = 0;
          };

          script =
            let
              wg = lib.getExe pkgs.wireguard-tools;
              wg_setup = ''${wg} set ${network.name} peer "${network.otherMachine.wireguardPublicKey}" endpoint "${network.connectTo}"'';
            in
            ''
              ${wg_setup}
              # Re-execute 'wg' periodically to notice DNS / hostname changes.
              # Note this will not time out on transient DNS failures such as DNS names
              # because we have set 'WG_ENDPOINT_RESOLUTION_RETRIES=infinity'.
              # Also note that 'wg' limits its maximum retry delay to 20 seconds as of writing.
              while ${wg_setup}; do
                sleep 60;
              done
            '';
        };
      })
      networks));
  };
}
