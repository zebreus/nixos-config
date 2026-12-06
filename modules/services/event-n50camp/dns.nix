{ lib, config, ... }:
let
  staticRecord = subdomain: { staticIp4, staticIp6, ... }: (
    (if staticIp4 == null then "" else ''
      ${subdomain} IN A ${staticIp4}
    '')
    +
    (if staticIp6 == null then "" else ''
      ${subdomain} IN AAAA ${staticIp6}
    '')
  );

  inherit (config.meta.services.event-n50camp) host baseDomains primaryBaseDomain;
  n50Server = config.meta.machines.${host};

  # The primary base domain is a zone of its own inside one of the base
  # domains, delegated to our nameservers. Whoever runs the base domain later
  # only has to carry the delegation over and the zone stays ours.
  parentBaseDomain = lib.findFirst (base: lib.hasSuffix ".${base}" primaryBaseDomain) null baseDomains;
  delegation =
    if parentBaseDomain == null then ""
    else
      let label = lib.removeSuffix ".${parentBaseDomain}" primaryBaseDomain;
      in ''
        ; ${primaryBaseDomain} is a zone of its own, delegated to our nameservers
      '' + lib.concatMapStrings
        (name: ''
          ${label} IN NS ${config.meta.machines.${name}.dns.name}.${config.modules.dns.mainDomain}.
        '')
        (builtins.attrNames config.meta.services.dns.hosts) + ''
        ; The DS of the zone's key-signing key, as knot made it on the primary
        ; (the key tag is the one in the zone's RRSIGs). It has to be updated
        ; if the primary ever makes new keys.
        ${label} IN DS 18541 13 2 FEC0C9C609DA438AF67F1E1FD7AA642E871C070948B3767BBCF79D9761132973;
      '';

  # The names the camp uses: the apex plus one subdomain per app.
  campNames = [ "@" ] ++ [ "engel" "cfp" "pretalx" "fahrplan" "tickets" "pad" "wiki" ];

  # The same set of records is published under every base domain and the
  # primary base domain, so all names resolve to the event server. The host
  # nginx then serves the apps on the primary and redirects the base domains to
  # it.
  recordsForZone = ''
    ; Records for the N50 camp event server
  '' + lib.concatMapStrings (name: staticRecord name n50Server) campNames;

  # n50.camp never serves content: its names resolve to the event server, which
  # answers with a redirect to the name that always points at the current camp
  # (see ./redirect.nix).
  redirectZone = ''
    ; Only redirects, to camp.n50.lat
  '' + lib.concatMapStrings (name: staticRecord name n50Server) campNames;
in
{
  config = lib.mkIf (host != null) {
    modules.dns.zones = lib.mkMerge (
      [
        { ${primaryBaseDomain} = recordsForZone; }
        { "n50.camp" = redirectZone; }
      ]
      ++ builtins.map
        (baseDomain: {
          ${baseDomain} = recordsForZone + lib.optionalString (baseDomain == parentBaseDomain) delegation;
        })
        baseDomains
    );
  };
}
