# The mesh trusts its own addresses, like the monitoring host's in
# ../monitoring. They only come in through the mesh's tunnels, and the
# unmanaged machines' one on ../vpn-gateway, so nothing else may claim them.
{ config, lib, ... }:
let
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  mesh = lib.concatMapStringsSep ", " (name: ''"${name}"'') ([ "lo" ]
    ++ map (machine: machine.vpn.interface) config.meta.self.vpn.peers
    ++ lib.optional config.meta.self.vpnGateway.enable "vpn-gateway");
in
{
  networking.nftables.tables.mesh = {
    family = "inet";
    content = ''
      chain prerouting {
        type filter hook prerouting priority raw; policy accept;
        iifname != { ${mesh} } ip6 saddr ${ipv6Prefix}::/48 drop
        iifname != { ${mesh} } ip saddr ${ipv4Prefix}.128/27 drop
      }
    '';
  };
}
