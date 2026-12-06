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

  inherit (config.meta.services.event-n50camp) host baseDomain primaryBaseDomain;
  n50Server = config.meta.machines.${host};

  # The names the camp uses: the apex plus one subdomain per app.
  names = [ "@" ] ++ [ "engel" "cfp" "pretalx" "fahrplan" "tickets" "pad" "wiki" ];

  # Every camp name resolves to the event server, which then either serves the
  # app or redirects to the year's site (see ./redirect.nix).
  recordsFor = domain: ''
    ; ${domain}
  '' + lib.concatMapStrings (name: staticRecord name n50Server) names;

  # The year's site is a zone of its own inside the camp's domain, delegated to
  # our nameservers, so it stays ours if the camp domain is delegated elsewhere.
  year = lib.removeSuffix ".${baseDomain}" primaryBaseDomain;
  delegation = ''
    ; ${primaryBaseDomain} is a zone of its own, delegated to our nameservers
  '' + lib.concatMapStrings
    (name: ''
      ${year} IN NS ${config.meta.machines.${name}.dns.name}.${config.modules.dns.mainDomain}.
    '')
    (builtins.attrNames config.meta.services.dns.hosts) + ''
    ; The DS of the zone's key-signing key, as knot made it on the primary
    ; (the key tag is the one in the zone's RRSIGs). It has to be updated
    ; if the primary ever makes new keys.
    ${year} IN DS 18541 13 2 FEC0C9C609DA438AF67F1E1FD7AA642E871C070948B3767BBCF79D9761132973;
  '';
in
{
  config = lib.mkIf (host != null) {
    modules.dns.zones = {
      ${primaryBaseDomain} = recordsFor primaryBaseDomain;
      ${baseDomain} = recordsFor baseDomain + delegation;
      "n50.camp" = recordsFor "n50.camp";
    };
  };
}
