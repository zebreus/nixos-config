# The dn42 peering router: bird's BGP config for the peerings (./tunnels.nix).
# The rest of the mesh only learns summary routes for dn42 from it.
{ config, lib, pkgs, ... }:
let
  thisMachine = config.meta.self;
  inherit (config.meta) ipv6Prefix ipv4Prefix;

  script = pkgs.writeShellScriptBin "update-roa" ''
    mkdir -p /etc/bird/
    ${pkgs.curl}/bin/curl -sfSLR {-o,-z}/etc/bird/roa_dn42_v6.conf https://dn42.burble.com/roa/dn42_roa_bird2_6.conf
    ${pkgs.curl}/bin/curl -sfSLR {-o,-z}/etc/bird/roa_dn42.conf https://dn42.burble.com/roa/dn42_roa_bird2_4.conf
    ${config.services.bird.package}/bin/birdc c
    ${config.services.bird.package}/bin/birdc reload filters in all
  '';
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

    systemd = {
      timers.dn42-roa = {
        description = "Trigger a ROA table update";

        timerConfig = {
          OnBootSec = "5m";
          OnUnitInactiveSec = "10m";
          Unit = "dn42-roa.service";
        };

        wantedBy = [ "timers.target" ];
        before = [ "bird.service" ];
      };

      services = {
        dn42-roa = {
          after = [ "network.target" "bird.service" ];
          description = "DN42 ROA Updated";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${script}/bin/update-roa";
          };
        };
      };
    };

    services.bird = {
      enable = true;
      autoReload = true;
      preCheckConfig = lib.mkOrder 2 ''
        # Remove roa files for checking, because they are only available at runtime
        sed -i 's|include "/etc/bird/roa_dn42.conf";||' bird.conf
        sed -i 's|include "/etc/bird/roa_dn42_v6.conf";||' bird.conf

        cat -n bird.conf
      '';
      config = ''
        define OWNAS = 4242421403;
        define OWNNET = ${ipv4Prefix}.128/27;
        define OWNNETv6 = ${ipv6Prefix}::/48;
        define OWNNETSET = [ ${ipv4Prefix}.128/27 ];
        define OWNNETSETv6 = [ ${ipv6Prefix}::/48 ];

        ipv4 table bgp4;
        ipv6 table bgp6;

        function is_self_net() {
          return net ~ OWNNETSET;
        }

        function is_self_net_v6() {
          return net ~ OWNNETSETv6;
        }

        function is_valid_network() {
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

        function is_valid_network_v6() {
          return net ~ [
            fd00::/8{44,64} # ULA address space as per RFC 4193
          ];
        }

        roa4 table dn42_roa;
        roa6 table dn42_roa_v6;

        protocol static {
            roa4 { table dn42_roa; };
            include "/etc/bird/roa_dn42.conf";
        };

        protocol static {
            roa6 { table dn42_roa_v6; };
            include "/etc/bird/roa_dn42_v6.conf";
        };

        protocol static {
            route OWNNET unreachable;

            ipv4 {
                import all;
                export none;
            };
        }

        protocol static {
            route OWNNETv6 unreachable;

            ipv6 {
                import all;
                export none;
            };
        }

        # The rest of the mesh reaches all of dn42 through this router, so
        # babel carries these summaries instead of the whole BGP table.
        protocol static {
            route 172.20.0.0/14 unreachable;
            route 172.31.0.0/16 unreachable;
            route 10.0.0.0/8 unreachable;

            ipv4 {
                import all;
                export none;
            };
        }

        protocol static {
            route fd00::/8 unreachable;

            ipv6 {
                import all;
                export none;
            };
        }

        # The peerings' routes go to the master table, from which the kernel
        # protocol installs them. Our own network goes the other way, to the
        # peers.
        protocol pipe bgp6_to_master6 {
                table bgp6;
                peer table master6;
                export where source = RTS_BGP;
                import where source = RTS_STATIC && net = OWNNETv6;
        }
        protocol pipe bgp4_to_master4 {
                table bgp4;
                peer table master4;
                export where source = RTS_BGP;
                import where source = RTS_STATIC && net = OWNNET;
        }

        template bgp dnpeers {
            local as OWNAS;
            # path metric 1;
            
            enable extended messages on;
            graceful restart on;
            long lived graceful restart on;
          
            ipv4 {
                table bgp4;
                extended next hop on;
                next hop self on;
                import filter {
                  if !is_valid_network() then {
                    print "[dn42v4] Not importing ", net, " because it is not a valid IPv4 network", bgp_path;
                    reject;
                  }
                  if is_self_net() then {
                    print "[dn42v4] Not importing ", net, " because it is selfnet ", bgp_path;
                    reject;
                  }
                  if (roa_check(dn42_roa, net, bgp_path.last) != ROA_VALID) then {
                    print "[dn42v4] Not importing ", net, " because the ROA check failed for ASN ", bgp_path.last, " Full ASN path: ", bgp_path;
                    reject;
                  }
                  # if bgp_path.last = bgp_path.first then {
                  #   bgp_path = [ bgp_path.last ];
                  # }
                  
                  print "[dn42v4] Importing ", net, " AS PATH: ", bgp_path;
                  accept;
                };
                export filter {
                  if !is_valid_network() then {
                    print "[dn42v4] Not exporting ", net, " because it isnt a valid network";
                    reject;
                  }
                  if source !~ [RTS_STATIC, RTS_BGP] then {
                    print "[dn42v4] Not exporting ", net, " because it is not static or BGP, but ", source;
                    reject;
                  }

                  print "[dn42v4] Exporting ", net, " via ", bgp_path;
                  accept;
                };
                import limit 9000 action block;
            };
          
            ipv6 {
                table bgp6;
                extended next hop on;
                next hop self on;
                import filter {
                  if !is_valid_network_v6() then {
                    print "[dn42] Not importing ", net, " because it is not a valid IPv6 network", bgp_path;
                    reject;
                  }
                  if is_self_net_v6() then {
                    print "[dn42] Not importing ", net, " because it is selfnet ", bgp_path;
                    reject;
                  }

                  if (roa_check(dn42_roa_v6, net, bgp_path.last) != ROA_VALID) then {
                    print "[dn42] Not importing ", net, " because the ROA check failed for ASN ", bgp_path.last, " Full ASN path: ", bgp_path;
                    reject;
                  }

                  print "[dn42] Importing ", net, " AS PATH: ", bgp_path;
                  accept;
                };
                export filter {
                  if !is_valid_network_v6() then {
                    print "[dn42] Not exporting ", net, " because it isnt a valid network";
                    reject;
                  }
                  if source !~ [RTS_STATIC, RTS_BGP] then {
                    print "[dn42] Not exporting ", net, " because it is not static or BGP, but ", source;
                    reject;
                  }

                  print "[dn42] Exporting ", net, " via ", bgp_path;
                  accept;
                };
                import limit 9000 action block; 
            };
        }
      '';
    };
  };
}
