# The camp is reachable under a stable name that follows it from year to year
# and one for this year's site: n50.camp redirects to camp.n50.lat, and
# camp.n50.lat redirects to 2026.camp.n50.lat. Every name redirects to the same
# name under the next domain, keeping path and subdomain, with a week of
# caching. The zones are in ./dns.nix.
{ config, lib, ... }:
let
  cfg = config.meta.self.event-n50camp;
  inherit (config.meta.services.event-n50camp) baseDomain primaryBaseDomain;

  subdomains = [ "engel" "cfp" "tickets" "pad" "wiki" "pretalx" "fahrplan" ];
  # The apex ("") and every app subdomain, with a trailing dot unless it is the
  # apex, so a name can be glued to any domain.
  names = [ "" ] ++ lib.map (sub: "${sub}.") subdomains;

  # n50.camp goes through the camp's own domain first, so it follows the camp
  # when the year's site moves to a new address.
  nextDomain = {
    "n50.camp" = baseDomain;
    ${baseDomain} = primaryBaseDomain;
  };

  # One map entry per name and redirect domain.
  mapEntries = lib.concatStrings (lib.mapAttrsToList
    (domain: next: lib.concatMapStrings (name: "${name}${domain} ${name}${next};\n") names)
    nextDomain);
in
{
  config = lib.mkIf cfg.enable {
    services.nginx = {
      enable = true;
      commonHttpConfig = ''
        # Where each redirect name sends its request.
        map $host $camp_target {
      '' + mapEntries + ''
        }
      '';
      virtualHosts = lib.mapAttrs
        (domain: _: {
          enableACME = true;
          forceSSL = true;
          serverAliases = lib.map (sub: "${sub}.${domain}") subdomains;
          locations."/".extraConfig = ''
            add_header Cache-Control "public, max-age=604800" always;
            return 301 $scheme://$camp_target$request_uri;
          '';
        })
        nextDomain;
    };
  };
}
