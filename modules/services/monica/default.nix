{ config, lib, ... }:
let
  cfg = config.meta.self.monica;
  domain = "${cfg.subDomain}.${cfg.baseDomain}";
  mailDomain = config.meta.services.mail.baseDomain;
  sender = "monica@${mailDomain}";
  # The guest's nginx, in front of php-fpm.
  port = 8223;
  credential = name: "/run/credentials/monica-setup.service/${name}";
in
{
  imports = [ ./dns.nix ];

  config = lib.mkIf cfg.enable {
    age.secrets = lib.genAttrs [ "monica_app_key" "monica_mail_password" ] (_: { });

    isocon.monica = {
      tcpPorts = [{ inherit port; }];
      # Reminders through Stalwart on this host.
      outgoingTcpPorts = [{ port = 465; local = true; global = false; }];
      persist = [
        # Uploads, sessions and the keys of the API's tokens.
        { path = "/var/lib/monica"; backup = true; }
        { path = "/var/lib/mysql"; backup = true; }
      ];
      credentials = {
        app_key = config.age.secrets.monica_app_key.path;
        mail_password = config.age.secrets.monica_mail_password.path;
      };
      config = {
        imports = [ ./module.nix ];
        system.stateVersion = "26.11";
        services.monica = {
          enable = true;
          hostname = domain;
          appURL = "https://${domain}";
          appKeyFile = credential "app_key";
          nginx.listen = [{ addr = "0.0.0.0"; inherit port; }];
          mail = {
            host = "mail.${mailDomain}";
            port = 465;
            # Implicit TLS, on this port.
            encryption = "tls";
            from = sender;
            fromName = "Monica";
            user = sender;
            passwordFile = credential "mail_password";
          };
          config = {
            # Only the first account may sign up.
            APP_DISABLE_SIGNUP = true;
            # The host's nginx terminates TLS and passes the clients' addresses.
            APP_TRUSTED_PROXIES = "*";
            SESSION_SECURE_COOKIE = lib.mkForce true;
            # It would send the number of contacts to monicahq.com every week.
            CHECK_VERSION = false;
            # Into the journal, instead of a file that grows forever.
            LOG_CHANNEL = "syslog";
          };
        };
        systemd.services.monica-setup.serviceConfig.LoadCredential = [ "app_key" "mail_password" ];
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        enableACME = true;
        forceSSL = true;
        locations."/".proxyPass = "http://127.0.0.1:${toString port}";
      };
    };
  };
}
