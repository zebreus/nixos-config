# n50.camp only redirects to camp.n50.lat, the name that always points at the
# current camp, keeping path and subdomain. It never serves content, so all its
# names share one vhost and one certificate. Independent of the event's
# base domains: it stays a redirect whatever the camp is called this year.
{ config, lib, ... }:
let
  cfg = config.meta.self.event-n50camp;
  inherit (config.meta.services.event-n50camp) host;
  server = config.meta.machines.${host};

  source = "n50.camp";
  target = "camp.n50.lat";
  # The names the camp uses; each one has to redirect to its counterpart.
  subdomains = [ "engel" "cfp" "tickets" "pad" "wiki" "pretalx" "fahrplan" ];
in
{
  config = lib.mkMerge [
    # Every machine knows the zone, but only the DNS servers serve it.
    (lib.mkIf (host != null) {
      modules.dns.zones.${source} = ''
        ; Only redirects, to ${target}
      '' + lib.concatMapStrings
        (name: ''
          ${name} IN A ${server.staticIp4}
          ${name} IN AAAA ${server.staticIp6}
        '')
        ([ "@" ] ++ subdomains);
    })

    # The redirect itself only runs where the event runs; the DNS records point
    # there, so the other machines' nginx would never see a request.
    (lib.mkIf cfg.enable {
      services.nginx = {
        enable = true;
        commonHttpConfig = ''
          # The name of the current camp for whatever host redirects to it.
          map $host $n50_camp_target {
              ${source} ${target};
              ~^(?<n50_camp_sub>.+)\.n50\.camp$ $n50_camp_sub.${target};
          }
        '';
        virtualHosts.${source} = {
          enableACME = true;
          forceSSL = true;
          serverAliases = lib.map (sub: "${sub}.${source}") subdomains;
          locations."/".extraConfig = ''
            add_header Cache-Control "public, max-age=604800" always;
            return 301 $scheme://$n50_camp_target$request_uri;
          '';
        };
      };
    })
  ];
}
