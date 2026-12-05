# The dn42 BGP speaker: bird in an isolated container (../../helpers/isocon).
# It peers with the networks of ./peerings.nix over pasta, which carries the
# sessions through the tunnels and the exchange on the host, and hands its
# routes to the host's bird. For that the guest needs no access to the host's
# network stack.
{ ipv4Prefix, ipv6Prefix, exchangeAddresses, address4, address6, gateway4 }:
{ config, lib, pkgs, ... }:
let
  peerings = import ./peerings.nix;
  tunnels = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) peerings;
  exchange = lib.filterAttrs (_: peering: peering.enable && peering ? neighbors) peerings;

  # Our address on the exchange LAN by family, which the peers there expect as
  # the next hop of our routes.
  exchangeAddress = v6: lib.head (lib.splitString "/" (lib.findFirst (address: lib.hasInfix ":" address == v6) (throw "no address of this family on the exchange") exchangeAddresses));

  # pasta hands the peers' connections from the tunnels to our link-local
  # address on eth0. It can't connect to link-local addresses in the tunnels
  # itself, as it would use the host's default interface, so the peers open
  # the sessions. They reach us at our address in their tunnel, which the export
  # filters set as the next hop.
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

  roa = pkgs.writeShellScriptBin "update-roa" ''
    mkdir -p /etc/bird/
    ${pkgs.curl}/bin/curl -sfSLR {-o,-z}/etc/bird/roa_dn42_v6.conf https://dn42.burble.com/roa/dn42_roa_bird2_6.conf
    ${pkgs.curl}/bin/curl -sfSLR {-o,-z}/etc/bird/roa_dn42.conf https://dn42.burble.com/roa/dn42_roa_bird2_4.conf
    # bird includes them, so it needs them even if a download failed.
    : >> /etc/bird/roa_dn42_v6.conf
    : >> /etc/bird/roa_dn42.conf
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
      sed -i 's|include "/etc/bird/roa_dn42.conf";||' bird.conf
      sed -i 's|include "/etc/bird/roa_dn42_v6.conf";||' bird.conf
    '';
    config = import ./bgp.nix { inherit ipv4Prefix ipv6Prefix; routerId = address4; }
      + lib.concatStringsSep "\n" (tunnelSessions ++ exchangeSessions)
      + ''
      # The host's bird asks for the routes, over pasta's gateway. It picks
      # their next hops itself (./default.nix).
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

  systemd = {
    # bird without a kernel protocol only binds port 179, so NET_BIND_SERVICE
    # from the sandbox is enough. The NixOS unit also asks for NET_ADMIN and
    # NET_RAW, which the sandbox does not have.
    services.bird.serviceConfig = {
      CapabilityBoundingSet = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
      AmbientCapabilities = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
    };
    # The ROA tables come from the registry before bird starts and then every
    # ten minutes. Nothing persists them, so every start downloads them again.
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
}
