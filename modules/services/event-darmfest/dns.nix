{ lib, config, ... }:
let
  inherit (import ../../helpers/dns.nix { inherit lib; }) quoteTxtEntry;

  staticRecord = subdomain: { staticIp4, staticIp6, ... }: (
    (if staticIp4 == null then "" else ''
      ${subdomain} IN A ${staticIp4}
    '')
    +
    (if staticIp6 == null then "" else ''
      ${subdomain} IN AAAA ${staticIp6}
    '')
  );

  inherit (config.meta.services.event-darmfest) host baseDomains;
  eventServer = config.meta.machines.${host};

  # The same set of records is published verbatim under every base domain, so
  # all names resolve to the event server. The host nginx then serves the apps on
  # the primary base domain and redirects the secondaries to it.
  recordsForZone = ''
    ; Records for the darmfest event server
  '' +
  (staticRecord "@" eventServer) +
  (staticRecord "www" eventServer) +
  (staticRecord "engel" eventServer) +
  (staticRecord "tickets" eventServer) +
  (staticRecord "pad" eventServer) +
  (staticRecord "wiki" eventServer) + ''
    ; google site verification
    @ IN TXT ${quoteTxtEntry "google-site-verification=MALeUxuBug7rgptrtijQWhfIWCJ_AraTZwS00xUnAXQ"}
  '';
in
{
  config = lib.mkIf (host != null) {
    modules.dns.zones = lib.mkMerge (builtins.map
      (baseDomain: { ${baseDomain} = recordsForZone; })
      baseDomains);
  };
}
