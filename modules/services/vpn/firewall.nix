# The mesh trusts its own addresses, like the monitoring host's in
# ../monitoring. They only come in through the mesh's tunnels, and the
# unmanaged machines' one on ../vpn-gateway, so nothing else may claim them.
# The dn42 router forwards dn42 and the exchange into the mesh. From there,
# only the servers take new connections, as their firewalls are made for the
# internet. The other machines only get ICMP and answers.
{ config, lib, ... }:
let
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  mesh = lib.concatMapStringsSep ", " (name: ''"${name}"'') ([ "lo" ]
    ++ map (machine: machine.vpn.interface) config.meta.self.vpn.peers
    ++ lib.optional config.meta.self.vpnGateway.enable "vpn-gateway");
  clients = lib.filter (machine: !machine.isServer) (lib.attrValues config.meta.machines);
  addresses = attribute: lib.concatMapStringsSep ", " (machine: machine.${attribute}) clients;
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

      chain forward {
        type filter hook forward priority filter; policy accept;
        iifname != { ${mesh} } ct state new meta l4proto != { icmp, ipv6-icmp } ip6 daddr { ${addresses "antibuildingIp6"} } reject
        iifname != { ${mesh} } ct state new meta l4proto != { icmp, ipv6-icmp } ip daddr { ${addresses "antibuildingIp4"} } reject
      }
    '';
  };
}
