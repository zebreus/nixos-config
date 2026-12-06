# The names the tunnel peers connect to, <peering>.dn42 in our main domain,
# which point at the router. The mesh's own names in dn42 are in ../vpn/dn42.nix.
{ lib, config, ... }:
let
  inherit (config.meta.services.dn42) host;
  peerings = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) (import ./peerings.nix);
in
{
  config.modules.dns.zones.${config.modules.dns.mainDomain} = lib.mkIf (host != null) (''
    ; Records for dn42 peerings
  '' + lib.concatMapStrings
    (name: ''
      ; Peering ${name} is running on ${host}
      ${name}.dn42 IN CNAME ${host}.outside
    '')
    (builtins.attrNames peerings));
}
