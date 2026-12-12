{ config, lib, pkgs, ... }:
let
  thisMachine = config.meta.self;
  host = config.meta.machines.${config.meta.services.hermes.host};
  clients = map (name: config.meta.machines.${name}) config.meta.services.hermes.clients;
  monitoring = config.meta.machines.${config.meta.services.monitoring.host};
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
        # Also to matrix.zebre.us on this host, and to the monitoring's OTLP
        # receiver.
        outgoingTcpPorts = [
          { port = 53; }
          { port = 443; local = true; }
          { port = 4318; local = true; internal = true; global = false; }
        ];
        persist = [{ path = "/var/lib/hermes"; backup = true; }];
        credentials = {
          environment = config.age.secrets.hermes_environment.path;
          matrix = config.age.secrets.hermes_matrix_environment.path;
          session_token = config.age.secrets.hermes_session_token.path;
        };
        config = { config, lib, pkgs, ... }: {
          services.hermes-agent = {
            enable = true;
            # With what's missing from the full package, as Hermes can't add it
            # itself under Nix: the OTLP exporter, and what the document skills
            # need.
            package = pkgs.hermes-agent.override { extraDependencyGroups = [ "otlp" "documents" "documents-pdf" ]; };
            # Its Python, which the document skills look for first. Their
            # fallback, `hermes pm environment`, needs a source tree that the
            # Nix package lacks.
            extraPackages = [ config.services.hermes-agent.package.hermesVenv ];
            settings.model = {
              provider = "custom";
              base_url = "https://slopfarm.de/v1";
              api_mode = "chat_completions";
              key_env = "SLOPFARM_API_KEY";
              default = "slopfarm/recommended-option";
            };
            # Its list of models from Nous, useless with slopfarm.
            settings.model_catalog.enabled = false;
            # Voice messages are in German.
            settings.stt.language = "de";
            # The gateway's health metrics. Not yet the lifecycle events and
            # warnings: the monitoring has no store for traces and logs. The
            # install ID becomes the instance; Hermes can't save the one it
            # would make up.
            settings.monitoring = {
              install_id = thisMachine.name;
              gateway_health_export = {
                enabled = true;
                diagnostic_events_enabled = false;
              };
              export.otlp = {
                enabled = true;
                endpoint = "http://[${monitoring.antibuildingIp6}]:4318/v1/metrics";
              };
            };
            # As @bot:zebre.us, for me alone. Pairing can't work there: the bot
            # ignores invites from users it doesn't know yet.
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
