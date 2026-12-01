{ config, lib, ... }: {
  security.acme = {
    acceptTerms = true;
    defaults.webroot = "/var/lib/acme/acme-challenge/";
    defaults.email = "lennarteichhorn@googlemail.com";
    defaults.group = "nginx";
  };

  services.nginx = {
    # Only allow PFS-enabled ciphers with AES256
    sslCiphers = "AES256+EECDH:AES256+EDH:!aNULL";
    recommendedTlsSettings = true;
    recommendedOptimisation = true;
    recommendedGzipSettings = true;
    recommendedProxySettings = true;

    # We clean /tmp sometimes, so we need to move the temp directories to /run/nginx
    appendHttpConfig = ''
      client_body_temp_path /run/nginx/client_body_temp;
      proxy_temp_path       /run/nginx/proxy_temp;
      fastcgi_temp_path     /run/nginx/fastcgi_temp;
      uwsgi_temp_path       /run/nginx/uwsgi_temp;
      scgi_temp_path        /run/nginx/scgi_temp;
    '';
  };

  networking.firewall = lib.mkIf config.services.nginx.enable {
    allowedTCPPorts = [ 80 443 ];
  };
}
