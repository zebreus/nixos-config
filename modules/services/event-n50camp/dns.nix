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

  # The same set of records is published under every base domain and the
  # primary base domain, so all names resolve to the event server. The host
  # nginx then serves the apps on the primary and redirects the base domains to
  # it.
  recordsForZone = ''
    ; Records for the N50 camp event server
  '' +
  (staticRecord "@" n50Server) +
  (staticRecord "engel" n50Server) +
  (staticRecord "cfp" n50Server) +
  (staticRecord "pretalx" n50Server) +
  (staticRecord "fahrplan" n50Server) +
  (staticRecord "tickets" n50Server) +
  (staticRecord "pad" n50Server) +
  (staticRecord "wiki" n50Server);
in
{
  config = lib.mkIf (host != null) {
    modules.dns.zones = lib.mkMerge (
      [{ ${primaryBaseDomain} = recordsForZone; }]
      ++ builtins.map
        (baseDomain: {
          ${baseDomain} = recordsForZone + lib.optionalString (baseDomain == parentBaseDomain) delegation;
        })
        baseDomains
    );
  };
}
