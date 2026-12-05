# The dn42 peering router: the tunnels (./tunnels.nix) and the exchange
# (./cccb.nix) on the host, and bird in an isolated container (./guest.nix)
# that speaks BGP over them. The host's bird takes the routes from the
# container, installs them in the kernel and hands some to babel. The rest of
# the mesh only learns summary routes for dn42 from it.
{ config, lib, ... }:
let
  thisMachine = config.meta.self;
  inherit (config.meta) ipv4Prefix ipv6Prefix;

  peerings = import ./peerings.nix;
  tunnels = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) peerings;
  exchange = lib.filterAttrs (_: peering: peering.enable && peering ? neighbors) peerings;

  # The networks on the exchange whose routes the rest of the mesh gets.
  meshOrigins = lib.concatMap (peering: lib.attrNames peering.prefixes) (lib.attrValues exchange);
in
{
  # resolver.nix runs on every machine once there is a router.
  imports = [
    ./cccb.nix
    ./dns.nix
    ./resolver.nix
    ./tunnels.nix
  ];

  config = lib.mkIf thisMachine.dn42.enable {
    # TODO: Add proper IP filtering https://dn42.eu/howto/networksettings#other-non-trivial-pitfalls
    boot.kernel.sysctl = lib.mkMerge (map (machine: { "net.ipv4.conf.${machine.vpn.interface}.rp_filter" = 0; }) config.meta.self.vpn.peers);

    isocon.bird = {
      config = import ./guest.nix {
        inherit ipv4Prefix ipv6Prefix;
        exchangeAddresses = config.systemd.network.networks.cccb.address;
        inherit (config.isocon.bird) address4 address6 gateway4;
      };
      capabilities = [ "NET_ADMIN" ];
      tcpPorts = [{ port = 179; mode = "global"; ipv4 = true; ipv6 = true; }];
      # The exchange's IPv6 LAN counts as public for pasta.
      outgoingTcpPorts = [{ port = 179; internal = true; } { port = 53; } { port = 443; }];
      maxMemory = 2;
    };

    services.bird = {
      enable = true;
      autoReload = true;
      config = ''
        define OWNAS = 4242421403;
        define OWNNET = ${ipv4Prefix}.128/27;
        define OWNNETv6 = ${ipv6Prefix}::/48;

        # The rest of the mesh reaches all of dn42 through this router, so
        # babel carries these summaries instead of the whole BGP table.
        protocol static {
            route OWNNET unreachable;
            route 172.20.0.0/14 unreachable;
            route 172.31.0.0/16 unreachable;
            route 10.0.0.0/8 unreachable;

            ipv4 {
                import all;
                export none;
            };
        }

        protocol static {
            route OWNNETv6 unreachable;
            route fd00::/8 unreachable;

            ipv6 {
                import all;
                export none;
            };
        }

        # The container's next hops are useless here: those in the tunnels are
        # link-local, which iBGP can't carry. A tunnel peer's routes start with
        # its AS, so that picks the tunnel. The other routes are from the
        # exchange.
        filter container_routes {
            case bgp_path.first {
                ${lib.concatStringsSep "\n        " (lib.mapAttrsToList (interface: peering: "${peering.asNumber}: { ifname = \"${interface}\"; gw = ${peering.peerLinkLocal}; }") tunnels)}
                else: { ifname = "cccb"; gw = bgp_next_hop; }
            }
            if bgp_path.last ~ [ ${lib.concatStringsSep ", " meshOrigins} ] then to_mesh = true;
            accept;
        }

        # The container's bird listens behind pasta, which forwards its
        # sessions from the loopback address.
        protocol bgp from_container {
            local as OWNAS;
            neighbor 127.0.0.1 as OWNAS;
            source address 127.0.0.2;
            graceful restart on;
            long lived graceful restart on;

            ipv4 {
                import filter container_routes;
                export none;
            };
            ipv6 {
                import filter container_routes;
                export none;
            };
        }
      '';
    };
  };
}
