# The CCCB exchange: a box at the club bridges the exchange LAN into a GRETAP
# over WireGuard, so the router sits on the LAN like the other members and
# peers there directly. The box is a Debian container set up by hand, see
# /etc/systemd/network on root@172.23.42.84.
{ lib, config, ... }:
let
  peerings = lib.filterAttrs (_: peering: peering.enable && peering ? neighbors) (import ./peerings.nix);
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
      interfaces.cccb.allowedTCPPorts = [ 179 ];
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

    # A session per neighbor address, for the routes of its address family.
    # The few routes we take go to the rest of the mesh too.
    services.bird.config = lib.mkMerge (lib.concatLists (lib.mapAttrsToList
      (name: peering: map
        (neighbor:
          let
            v6 = lib.hasInfix ":" neighbor;
            family = if v6 then "6" else "4";
            accepted = lib.mapAttrs (_: lib.filter (prefix: lib.hasInfix ":" prefix == v6)) peering.prefixes;
            conditions = lib.mapAttrsToList (origin: prefixes: "(net ~ [ ${lib.concatStringsSep ", " prefixes} ] && bgp_path.last = ${origin})") (lib.filterAttrs (_: prefixes: prefixes != [ ]) accepted);
          in
          lib.mkAfter ''
            protocol bgp ${name}_v${family} {
                local as OWNAS;
                neighbor ${neighbor} as ${peering.asNumber};

                ipv${family} {
                    table bgp${family};
                    next hop self on;
                    ${if conditions == [ ] then "import none" else "import filter { if ${lib.concatStringsSep " || " conditions} then { to_mesh = true; accept; } reject; }"};
                    export where net ~ OWNNETSET${lib.optionalString v6 "v6"};
                };
            }
          '')
        peering.neighbors)
      peerings));
  };
}
