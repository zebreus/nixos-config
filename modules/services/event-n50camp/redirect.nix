# n50.camp only redirects to camp.n50.lat, the name that always points at the
# current camp, keeping path and subdomain. It never serves content, so all its
# names share one vhost and one certificate. Independent of the event's
# base domains: it stays a redirect whatever the camp is called this year. The
# zone is in ./dns.nix.
{ config, lib, ... }:
let
  cfg = config.meta.self.event-n50camp;

  source = "n50.camp";
  target = "camp.n50.lat";
  # The names the camp uses; each one has to redirect to its counterpart.
  subdomains = [ "engel" "cfp" "tickets" "pad" "wiki" "pretalx" "fahrplan" ];
in
{
  # The redirect itself only runs where the event runs; the DNS records point
  # there, so the other machines' nginx would never see a request.
  config = lib.mkIf cfg.enable {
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
  };
}
