{ config, lib, ... }:
let
  cfg = config.meta.self.vaultwarden;
  domain = "${cfg.subDomain}.${cfg.baseDomain}";
  # All mail to this domain reaches lennart (../mail).
  mailDomain = config.meta.services.mail.baseDomain;
  sender = "warden@${mailDomain}";
  port = 8222;
in
{
  imports = [
    ./dns.nix
    ./vaultwarden.nix
  ];

  config = lib.mkIf cfg.enable {
    age.secrets.warden_mail_password = { };

    isocon.vaultwarden = {
      tcpPorts = [{ inherit port; }];
      # Website icons from anywhere, and mail through Stalwart on this host.
      outgoingTcpPorts = [
        { port = 443; }
        { port = 465; local = true; global = false; }
      ];
      # The SQLite database, attachments, sends and the key that signs logins.
      persist = [{ path = "/var/lib/vaultwarden"; backup = true; }];
      credentials.smtp_password = config.age.secrets.warden_mail_password.path;
      config = {
        system.stateVersion = "26.11";
        services.vaultwarden = {
          enable = true;
          # Without ADMIN_TOKEN, there is no admin page, so no settings
          # besides these.
          config = {
            DOMAIN = "https://${domain}";
            ROCKET_ADDRESS = "0.0.0.0";
            ROCKET_PORT = port;
            # Accounts only for addresses at the mail domain, confirmed by
            # mail, so only lennart can sign up. Others join through invites
            # to an organization.
            SIGNUPS_ALLOWED = false;
            SIGNUPS_DOMAINS_WHITELIST = mailDomain;
            SIGNUPS_VERIFY = true;
            SMTP_HOST = "mail.${mailDomain}";
            SMTP_PORT = 465;
            SMTP_SECURITY = "force_tls";
            SMTP_FROM = sender;
            SMTP_FROM_NAME = "Vaultwarden";
            SMTP_USERNAME = sender;
            SMTP_PASSWORD_FILE = "/run/credentials/vaultwarden.service/smtp_password";
            # Filling basic auth prompts, in the browser extensions (turned on
            # per item) and in the Android app (patched in, ./vaultwarden.nix).
            EXPERIMENTAL_CLIENT_FEATURE_FLAGS = "enable-basic-auth-response,pm-47903-mobile-autofill-improvements-v1";
          };
        };
        systemd.services.vaultwarden.serviceConfig.LoadCredential = [ "smtp_password" ];
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          # Live sync of the clients.
          proxyWebsockets = true;
          # Attachments of up to 500 MB, the clients' limit.
          extraConfig = "client_max_body_size 525M;";
        };
      };
    };
  };
}
