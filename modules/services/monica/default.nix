{ config, lib, ... }:
let
  cfg = config.meta.self.monica;
  domain = "${cfg.subDomain}.${cfg.baseDomain}";
  mailDomain = config.meta.services.mail.baseDomain;
  sender = "monica@${mailDomain}";
  # The guest's nginx, in front of php-fpm.
  port = 8223;
in
{
  imports = [ ./dns.nix ./sync.nix ];

  config = lib.mkIf cfg.enable {
    age.secrets = {
      monica_app_key = { };
      monica_mail_password = { };
    };

    isocon.monica = {
      tcpPorts = [{ inherit port; }];
      # Have I Been Pwned, which Monica asks whether a new password leaked, and
      # reminders through Stalwart on this host.
      outgoingTcpPorts = [
        { port = 443; }
        { port = 465; local = true; global = false; }
      ];
      persist = [
        # Uploads and the keys of the API's tokens.
        { path = "/var/lib/monica_6"; backup = true; }
        { path = "/var/lib/postgresql"; backup = true; }
      ];
      credentials = {
        app_key = config.age.secrets.monica_app_key.path;
        mail_password = config.age.secrets.monica_mail_password.path;
      };
      config = {
        # Not the host's: it decides the version of postgresql and so of its
        # data directory.
        system.stateVersion = "26.11";
        services.monica_6 = {
          enable = true;
          hostName = domain;
          settings = {
            APP_KEY_FILE = "/run/credentials/@system/app_key";
            # My account exists. Monica has no other way to make one, so a new
            # instance needs it on until its first account signed up.
            MONICA_REGISTRATION_ENABLED = false;
            # The host's nginx terminates TLS and passes the clients' addresses.
            APP_TRUSTED_PROXIES = "*";
            SESSION_SECURE_COOKIE = true;
            MAIL_MAILER = "smtp";
            # Implicit TLS, on this port.
            MAIL_SCHEME = "smtps";
            MAIL_HOST = "mail.${mailDomain}";
            MAIL_PORT = 465;
            MAIL_USERNAME = sender;
            MAIL_PASSWORD_FILE = "/run/credentials/@system/mail_password";
            MAIL_FROM_ADDRESS = sender;
            MAIL_FROM_NAME = "Monica";
          };
        };
        services.nginx.virtualHosts.${domain}.listen = [{ addr = "0.0.0.0"; inherit port; }];
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          # Monica's limit, for photos, documents and account imports.
          extraConfig = "client_max_body_size 512m;";
        };
      };
    };
  };
}
