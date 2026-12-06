# The WebSocket-to-SSH bridge to the VPS at nowhere.<baseDomain>: nginx takes
# the TLS connection and websockify turns it into an SSH connection.
{ config, lib, pkgs, ... }:
let
  cfg = config.meta.self.nowhere;
  websockify = pkgs.python312Packages.websockify.overridePythonAttrs (_: { doCheck = false; });
in
{
  imports = [ ./dns.nix ];

  config = lib.mkIf cfg.enable {
    services.nginx = {
      enable = true;
      virtualHosts."web.nowhere.${cfg.baseDomain}" = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:8081";
          proxyWebsockets = true;
          extraConfig = ''
            # Only allow WebSocket upgrades
            if ($http_upgrade != "websocket") {
              return 426;
            }
            if ($http_connection !~* "upgrade") {
              return 426;
            }

            proxy_buffering off;
            proxy_read_timeout 1h;
            proxy_send_timeout 1h;

            # Allow connections from any origin
            add_header Access-Control-Allow-Origin "*" always;
            if ($request_method = OPTIONS) {
              return 204;
            }
          '';
        };
      };
    };

    systemd.services.websockify-nowhere = {
      description = "WebSocket-to-SSH proxy for nowhere.${cfg.baseDomain}";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" "nss-lookup.target" ];
      wants = [ "network-online.target" "nss-lookup.target" ];
      serviceConfig = {
        DynamicUser = true;
        ExecStart = "${websockify}/bin/websockify 127.0.0.1:8081 nowhere.${cfg.baseDomain}:22";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
  };
}
