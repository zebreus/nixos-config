# The dn42 peering router: the tunnels (./tunnels.nix) and the exchange
# (./cccb.nix) on the host, and bird in an isolated container that speaks BGP
# over them. The host's bird takes the routes from the container, installs them
# in the kernel and hands some to babel. The rest of the mesh only learns
# summary routes for dn42 from it. What every machine needs to use dn42 is in
# ../dn42-local.
{ config, lib, pkgs, ... }:
let
  thisMachine = config.meta.self;
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  inherit (config.isocon.bird) address4 address6 gateway4;

  peerings = import ./peerings.nix;
  tunnels = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) peerings;
  exchange = lib.filterAttrs (_: peering: peering.enable && peering ? neighbors) peerings;

  # The container's ROA tables, which survive its restarts.
  roaDir = "/var/lib/dn42-roa";

  # The networks on the exchange whose routes the rest of the mesh gets.
  meshOrigins = lib.concatMap (peering: lib.attrNames peering.prefixes) (lib.attrValues exchange);

  # Our address on the exchange by family, which the peers there expect as the
  # next hop of our routes. The box puts it on the LAN for them.
  exchangeAddress = v6: lib.head (lib.splitString "/" (lib.findFirst (address: lib.hasInfix ":" address == v6) (throw "no address of this family on the exchange") config.systemd.network.networks.cccb_wg.address));

  # pasta hands the peers' connections from the tunnels to the container's
  # link-local address on eth0. It can't connect to link-local addresses in the
  # tunnels itself, as it would use the host's default interface, so the peers
  # open the sessions. They reach us at our address in their tunnel, which the
  # export filters set as the next hop.
  tunnelSessions = lib.mapAttrsToList
    (name: peering: ''
      protocol bgp ${name} from dnpeers {
          neighbor ${peering.peerLinkLocal}%eth0 as ${peering.asNumber};
          passive on;

          # The import tables let bird revalidate the routes a ROA update
          # affects by itself (rpki reload).
          ipv4 {
              table bgp4;
              import table on;
              extended next hop on;
              import filter dn42_import_v4;
              export filter { dn42_export_v4(${peering.ownLinkLocal}); };
              import limit 9000 action block;
          };

          ipv6 {
              table bgp6;
              import table on;
              import filter dn42_import_v6;
              export filter { dn42_export_v6(${peering.ownLinkLocal}); };
              import limit 9000 action block;
          };
      }
    '')
    tunnels;

  exchangeSessions = lib.concatLists (lib.mapAttrsToList
    (name: peering: map
      (neighbor:
        let
          v6 = lib.hasInfix ":" neighbor;
          family = if v6 then "6" else "4";
          accepted = lib.mapAttrs (_: lib.filter (prefix: lib.hasInfix ":" prefix == v6)) peering.prefixes;
          conditions = lib.mapAttrsToList (origin: prefixes: "(net ~ [ ${lib.concatStringsSep ", " prefixes} ] && bgp_path.last = ${origin})") (lib.filterAttrs (_: prefixes: prefixes != [ ]) accepted);
        in
        ''
          protocol bgp ${name}_v${family} {
              local as OWNAS;
              neighbor ${neighbor} as ${peering.asNumber};
              multihop;
              graceful restart on;
              source address ${if v6 then address6 else address4};

              ipv${family} {
                  table bgp${family};
                  next hop self on;
                  next hop address ${exchangeAddress v6};
                  ${if conditions == [ ] then "import none" else "import filter { if ${lib.concatStringsSep " || " conditions} then accept; reject; }"};
                  export where net ~ OWNNETSET${lib.optionalString v6 "v6"};
              };
          }
        '')
      peering.neighbors)
    exchange);
in
{
  imports = [
    ./cccb.nix
    ./dns.nix
    ./tunnels.nix
  ];

  config = lib.mkIf thisMachine.dn42Router.enable {
    # The BGP speaker: bird in an isolated container (../../helpers/isocon). It
    # peers with the networks of ./peerings.nix over pasta, which carries the
    # sessions through the tunnels and the exchange, and hands its routes to the
    # host's bird. For that it needs no access to the host's network stack.
    isocon.bird = {
      dns = true;
      # config is the guest's in here.
      config = { config, ... }:
        let
          roa = pkgs.writeShellScriptBin "update-roa" ''
            # A table from burble, or from Kioubit if that fails, if it is newer
            # than ours. bird includes the file, so only a complete table
            # replaces it.
            fetch() {
              file=${roaDir}/$1
              for url in "$2" "$3"; do
                rm -f "$file.new"
                ${pkgs.curl}/bin/curl -sfSLR -z "$file" -o "$file.new" "$url" || continue
                # Not modified, so curl wrote nothing.
                [ -e "$file.new" ] || break
                if grep -qs '^route ' "$file.new"; then mv "$file.new" "$file"; break; fi
              done
              rm -f "$file.new"
            }
            fetch roa_dn42.conf https://dn42.burble.com/roa/dn42_roa_bird2_4.conf 'https://kioubit-roa.dn42.dev/?type=v4'
            fetch roa_dn42_v6.conf https://dn42.burble.com/roa/dn42_roa_bird2_6.conf 'https://kioubit-roa.dn42.dev/?type=v6'
            # bird includes them, so it needs them before the first download.
            : >> ${roaDir}/roa_dn42.conf
            : >> ${roaDir}/roa_dn42_v6.conf
            # Not before bird runs, which reads them when it starts.
            if [ -S /run/bird/bird.ctl ]; then
              ${config.services.bird.package}/bin/birdc configure
            fi
          '';
        in
        {
          services.bird = {
            enable = true;
            autoReload = true;
            preCheckConfig = lib.mkOrder 2 ''
              # Remove roa files for checking, because they are only available at runtime
              sed -i 's|include "${roaDir}/roa_dn42.conf";||' bird.conf
              sed -i 's|include "${roaDir}/roa_dn42_v6.conf";||' bird.conf
            '';
            config = ''
              define OWNAS = 4242421403;
              define OWNNET = ${ipv4Prefix}.128/27;
              define OWNNETv6 = ${ipv6Prefix}::/48;
              define OWNNETSET = [ ${ipv4Prefix}.128/27 ];
              define OWNNETSETv6 = [ ${ipv6Prefix}::/48 ];

              router id ${address4};

              # After a restart, bird waits this long at most for the peers to
              # come back and send all their routes, before it sends its own.
              # Until then, everyone keeps ours from before the restart. Peers
              # running bird reconnect only after their error wait of 60 s.
              graceful restart wait 90;

              ipv4 table bgp4;
              ipv6 table bgp6;
              roa4 table dn42_roa;
              roa6 table dn42_roa_v6;

              protocol device {}

              function is_self_net() -> bool {
                return net ~ OWNNETSET;
              }

              function is_self_net_v6() -> bool {
                return net ~ OWNNETSETv6;
              }

              function is_valid_network() -> bool {
                return net ~ [
                  172.20.0.0/14{21,29}, # dn42
                  172.20.0.0/24{28,32}, # dn42 Anycast
                  172.21.0.0/24{28,32}, # dn42 Anycast
                  172.22.0.0/24{28,32}, # dn42 Anycast
                  172.23.0.0/24{28,32}, # dn42 Anycast
                  172.31.0.0/16+,       # ChaosVPN
                  10.100.0.0/14+,       # ChaosVPN
                  10.127.0.0/16{16,32}, # neonetwork
                  10.0.0.0/8{15,24}     # Freifunk.net
                ];
              }

              function is_valid_network_v6() -> bool {
                return net ~ [
                  fd00::/8{44,64} # ULA address space as per RFC 4193
                ];
              }

              filter dn42_import_v4 {
                if is_valid_network() && !is_self_net() && roa_check(dn42_roa, net, bgp_path.last) = ROA_VALID then accept;
                reject;
              };

              function dn42_export_v4(ip next_hop) {
                if !is_valid_network() || source !~ [RTS_STATIC, RTS_BGP] then reject;
                bgp_next_hop = next_hop;
                accept;
              }

              filter dn42_import_v6 {
                if is_valid_network_v6() && !is_self_net_v6() && roa_check(dn42_roa_v6, net, bgp_path.last) = ROA_VALID then accept;
                reject;
              };

              function dn42_export_v6(ip next_hop) {
                if !is_valid_network_v6() || source !~ [RTS_STATIC, RTS_BGP] then reject;
                bgp_next_hop = next_hop;
                accept;
              }

              protocol static {
                  roa4 { table dn42_roa; };
                  include "${roaDir}/roa_dn42.conf";
              };

              protocol static {
                  roa6 { table dn42_roa_v6; };
                  include "${roaDir}/roa_dn42_v6.conf";
              };

              # Our own network goes to the peers.
              protocol static {
                  route OWNNET unreachable;

                  ipv4 {
                      table bgp4;
                      import all;
                      export none;
                  };
              }

              protocol static {
                  route OWNNETv6 unreachable;

                  ipv6 {
                      table bgp6;
                      import all;
                      export none;
                  };
              }

              template bgp dnpeers {
                  local as OWNAS;

                  enable extended messages on;
                  graceful restart on;
                  long lived graceful restart on;
              }

              ${lib.concatStringsSep "\n" (tunnelSessions ++ exchangeSessions)}
              # The host's bird asks for the routes, over pasta's gateway. It
              # picks their next hops itself (from_container).
              protocol bgp to_host {
                  local as OWNAS;
                  neighbor ${gateway4} as OWNAS;
                  passive on;
                  graceful restart on;
                  long lived graceful restart on;

                  ipv4 {
                      table bgp4;
                      import none;
                      export where source = RTS_BGP;
                  };
                  ipv6 {
                      table bgp6;
                      import none;
                      export where source = RTS_BGP;
                  };
              }
            '';
          };

          # The dn42 sessions for the monitoring host, which the host's own
          # exporter (../vpn) doesn't see.
          services.prometheus.exporters.bird = {
            enable = true;
            listenAddress = "[::]";
            port = 9325;
          };

          systemd = {
            # bird without a kernel protocol only binds port 179, so
            # NET_BIND_SERVICE from the sandbox is enough. The NixOS unit also
            # asks for NET_ADMIN and NET_RAW, which the sandbox does not have.
            services.bird.serviceConfig = {
              CapabilityBoundingSet = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
              AmbientCapabilities = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
              # The container restarts whenever its config changes. bird
              # restarts gracefully (BGP graceful restart), so the host and the
              # peers keep its routes meanwhile. The forwarding is in the
              # host's kernel, so it is preserved, as -R tells them.
              ExecStart = lib.mkForce "${config.services.bird.package}/bin/bird -R -c /etc/bird/bird.conf";
              ExecStop = lib.mkForce "${config.services.bird.package}/bin/birdc graceful restart";
            };
            # The ROA tables come from the registry before bird starts and then
            # every ten minutes. If the downloads fail, bird keeps the last
            # ones, also across restarts.
            timers.dn42-roa = {
              description = "Trigger a ROA table update";
              timerConfig = {
                OnBootSec = "5m";
                OnUnitInactiveSec = "10m";
                Unit = "dn42-roa.service";
              };
              wantedBy = [ "timers.target" ];
            };
            services.dn42-roa = {
              after = [ "network.target" ];
              before = [ "bird.service" ];
              description = "DN42 ROA Updated";
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                Type = "oneshot";
                ExecStart = "${roa}/bin/update-roa";
              };
            };
          };
        };
      tcpPorts = [
        { port = 179; mode = "global"; ipv4 = true; ipv6 = true; }
        { port = 9325; mode = "global"; ipv4 = false; ipv6 = true; }
      ];
      # The exchange's IPv6 LAN counts as public for pasta.
      outgoingTcpPorts = [{ port = 179; internal = true; } { port = 443; }];
      persist = [{ path = roaDir; }];
      maxMemory = 2;
    };
    monitoring.scrapePorts = [ 9325 ];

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
                else: { ifname = "cccb_wg"; gw = bgp_next_hop; }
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
            # The container restarts gracefully, and this session keeps its
            # routes until it is back. bird would wait minutes to reconnect
            # (60 s after an error, 120 s per refused connect) to a peer that
            # is back in seconds.
            connect delay time 1;
            connect retry time 5;
            error wait time 5, 30;

            ipv4 {
                import filter container_routes;
                export none;
            };
            ipv6 {
                # The session runs over IPv4, and bird wants a next hop address
                # for IPv6 routes even if it sends none. This gives it the
                # IPv4 one.
                extended next hop on;
                import filter container_routes;
                export none;
            };
        }
      '';
    };
  };
}
