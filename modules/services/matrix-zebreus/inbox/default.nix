# Reads the chats that the bridges deliver to @inbox (../default.nix) for
# Hermes, and links Signal and WhatsApp on a web page.
{ config, lib, pkgs, ... }:
let
  cfg = config.meta.self.matrixZebreus;
  port = 18011;
  inbox = pkgs.callPackage ./package.nix { };
in
{
  config = lib.mkIf cfg.enable {
    age.secrets = {
      matrix-zebreus_inbox_password = { };
      matrix-zebreus_inbox_token = { };
      matrix-zebreus_inbox_htpasswd.owner = "nginx";
      matrix-zebreus_inbox_login_hash = { };
    };

    isocon.inbox = {
      tcpPorts = [{ inherit port; ipv4 = false; ipv6 = true; }];
      # Synapse and the bridges, through the host's nginx.
      outgoingTcpPorts = [{ port = 443; local = true; global = false; }];
      persist = [{ path = "/var/lib/inbox"; backup = true; }];
      credentials = {
        password = config.age.secrets.matrix-zebreus_inbox_password.path;
        token = config.age.secrets.matrix-zebreus_inbox_token.path;
        login = config.age.secrets.matrix-zebreus_inbox_login_hash.path;
      };
      config = {
        users.users.inbox = {
          isSystemUser = true;
          group = "inbox";
        };
        users.groups.inbox = { };
        systemd.services.inbox = {
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          environment = {
            INBOX_HOMESERVER = "https://matrix.${cfg.baseDomain}";
            INBOX_USER = "@inbox:${cfg.baseDomain}";
            INBOX_LISTEN = "[::]:${toString port}";
          };
          serviceConfig = {
            ExecStart = lib.getExe inbox;
            User = "inbox";
            # Its Matrix session, keys and the chats.
            StateDirectory = "inbox";
            StateDirectoryMode = "0700";
            LoadCredential = [ "password" "login" ];
            EnvironmentFile = "/run/credentials/@system/token";
            Restart = "always";
          };
        };
      };
    };

    services.nginx.virtualHosts."inbox.${cfg.baseDomain}" = {
      enableACME = true;
      forceSSL = true;
      # The page, which then asks for a password of its own. The API only takes
      # Hermes' token.
      basicAuthFile = config.age.secrets.matrix-zebreus_inbox_htpasswd.path;
      locations = {
        "/".proxyPass = "http://[::1]:${toString port}";
        "/api/" = {
          proxyPass = "http://[::1]:${toString port}";
          extraConfig = "auth_basic off;";
        };
      };
    };
  };
}
