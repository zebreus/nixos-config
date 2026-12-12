{ config, lib, pkgs, ... }:
let
  thisMachine = config.meta.self;
  host = config.meta.machines.${config.meta.services.hermes.host};
  clients = map (name: config.meta.machines.${name}) config.meta.services.hermes.clients;
  # Where the desktop application connects to.
  port = 9119;
in
{
  config = lib.mkMerge [
    (lib.mkIf thisMachine.hermes.enable {
      age.secrets = {
        hermes_environment = { };
        hermes_matrix_environment = { };
        hermes_session_token = { };
      };

      isocon.hermes = {
        # hermes binds :: for IPv6 only.
        tcpPorts = [{ inherit port; mode = "global"; ipv4 = false; ipv6 = true; }];
        # Also to matrix.zebre.us on this host.
        outgoingTcpPorts = [{ port = 53; } { port = 443; local = true; }];
        persist = [{ path = "/var/lib/hermes"; backup = true; }];
        credentials = {
          environment = config.age.secrets.hermes_environment.path;
          matrix = config.age.secrets.hermes_matrix_environment.path;
          session_token = config.age.secrets.hermes_session_token.path;
        };
        config = { lib, pkgs, ... }: {
          services.hermes-agent = {
            enable = true;
            package = pkgs.hermes-agent;
            settings.model = {
              provider = "custom";
              base_url = "https://slopfarm.de/v1";
              api_mode = "chat_completions";
              key_env = "SLOPFARM_API_KEY";
              default = "slopfarm/recommended-option";
            };
            # As @bot:zebre.us, for me alone. Pairing can't work there: the bot
            # ignores invites from users it doesn't know yet.
            extraDependencyGroups = [ "matrix" "matrix-e2ee" ];
            environment = {
              MATRIX_HOMESERVER = "https://matrix.zebre.us";
              MATRIX_E2EE_MODE = "required";
              MATRIX_ALLOWED_USERS = "@zebreus:zebre.us";
            };
            # What the desktop application connects to.
            backend = {
              mode = "serve";
              host = "::";
              inherit port;
              # The gateway reads it too, so both units load it.
              sessionTokenFile = "%d/session_token";
            };
          };
          # For cron jobs that survive restarts, but a user's systemd can't
          # start in the guest: PAM needs the setuid unix_chkpwd.
          users.users.hermes.linger = false;
          systemd.services = lib.genAttrs [ "hermes-agent" "hermes-backend" ] (_: {
            serviceConfig = {
              EnvironmentFile = map (name: "/run/credentials/@system/${name}") [ "environment" "matrix" ];
              LoadCredential = "session_token";
            };
          });
        };
      };

      networking.firewall.extraInputRules = lib.mkIf (clients != [ ]) ''
        ip6 saddr { ${lib.concatMapStringsSep ", " (client: client.antibuildingIp6) clients} } tcp dport ${toString port} accept
      '';
    })

    (lib.mkIf thisMachine.hermes.client {
      age.secrets.hermes_session_token = {
        owner = "lennart";
        inherit (config.users.users.lennart) group;
        mode = "0400";
      };

      environment.systemPackages = [
        (pkgs.hermes-agent.hermesDesktop.override {
          extraEnv.HERMES_DESKTOP_REMOTE_URL = "http://${host.fqdn}:${toString port}";
          extraRun = [ ''export HERMES_DESKTOP_REMOTE_TOKEN="$(< ${config.age.secrets.hermes_session_token.path})"'' ];
        })
      ];
    })
  ];
}
