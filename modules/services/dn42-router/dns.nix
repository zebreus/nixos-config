# The names the tunnel peers connect to, <peering>.dn42 in the infra domain,
# which point at the router. Also for disabled peerings, so that enabling one
# doesn't wait for a deploy of the DNS primary. The mesh's own names in dn42
# are in ../dns.
{ lib, config, ... }:
let
  inherit (config.meta.services.dn42Router) host;
  peerings = lib.filterAttrs (_: peering: !(peering ? neighbors)) (import ./peerings.nix);
in
{
  config.modules.dns.zones.${config.meta.infraDomain} = lib.mkIf (host != null) (''
    ; Records for dn42 peerings
  '' + lib.concatMapStrings
    (name: ''
      ; Peering ${name} on ${host}
      ${name}.dn42 IN CNAME ${host}.outside
    '')
    (builtins.attrNames peerings));
}
