{ lib, config, ... }:
with lib;
let
  cfg = config.meta.self.photos;
  domain = "${cfg.subDomain}.${cfg.baseDomain}";
  port = 18282;
in
{
  imports = [ ./dns.nix ];

  config = mkIf cfg.enable {
    # immich, its database and its machine learning run in a gVisor sandbox.
    # What they persist is in /var/lib/isocon/photos on the host.
    isocon.photos = {
      dns = true;
      tcpPorts = [{ inherit port; }];
      # Media, database, job queue, and the machine learning's models.
      persist = [
        { path = "/var/lib/immich"; }
        { path = "/var/lib/postgresql"; }
        { path = "/var/lib/redis-immich"; }
        { path = "/var/cache/immich"; }
      ];
      config.services.immich = {
        enable = true;
        inherit port;
        host = "0.0.0.0";
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          proxyWebsockets = true;
          recommendedProxySettings = true;
          extraConfig = ''
            client_max_body_size 50000M;
            proxy_read_timeout   600s;
            proxy_send_timeout   600s;
            send_timeout         600s;
          '';
        };
      };
    };
  };
}
