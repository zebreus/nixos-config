{ config, lib, pkgs, ... }:
let
  thisMachine = config.meta.self;
  host = config.meta.machines.${config.meta.services.hermes.host};
  clients = map (name: config.meta.machines.${name}) config.meta.services.hermes.clients;
  monitoring = config.meta.machines.${config.meta.services.monitoring.host};
  # Where the desktop application connects to.
  port = 9119;
  # Hermes' Google skill, but with our scopes. Hermes stops updating a skill
  # once its copy differs, so all of its files come from here, in the
  # package's version.
  googleSkill = lib.listToAttrs (map
    (file: {
      # Names can't refer to the store.
      name = lib.removePrefix "${pkgs.hermes-agent-source}/" (builtins.unsafeDiscardStringContext file);
      value = if lib.elem (baseNameOf file) [ "setup.py" "google_api.py" ] then withOurScopes file else builtins.path { path = file; };
    })
    (lib.filesystem.listFilesRecursive "${pkgs.hermes-agent-source}/skills/productivity/google-workspace"));
  withOurScopes = file:
    let
      scopes = names: lib.concatMapStrings (name: "    \"https://www.googleapis.com/auth/${name}\",\n") names;
      text = builtins.readFile file;
      patched = builtins.replaceStrings
        [ (scopes [ "gmail.readonly" "gmail.send" "gmail.modify" "calendar" "drive" "contacts.readonly" "spreadsheets" "documents" ]) ]
        [
          (scopes [
            # All it can read. Drive covers Docs, Sheets, Slides and Forms.
            # Not YouTube: Google doesn't allow its scopes together with
            # drive.file.
            "gmail.readonly"
            "calendar.readonly"
            "drive.readonly"
            "drive.activity.readonly"
            "forms.responses.readonly"
            "contacts.readonly"
            "contacts.other.readonly"
            "webmasters.readonly"
            "meetings.space.readonly"
            "blogger.readonly"
            "user.addresses.read"
            "user.birthday.read"
            "user.emails.read"
            "user.gender.read"
            "user.organization.read"
            "user.phonenumbers.read"
            # Writing only its own files and calendars, and tasks. No mail:
            # drafts only come with sending.
            "drive.file"
            "calendar.app.created"
            "tasks"
          ])
        ]
        text;
    in
    lib.throwIf (patched == text) "${file} asks Google for other scopes now" (pkgs.writeText (baseNameOf file) patched);
  # Its website, with Courier Prime cut down to ASCII, for the uppercase
  # headings, and to what else the pages use.
  site = pkgs.runCommand "bot.zebre.us" { nativeBuildInputs = [ (pkgs.python3.withPackages (python: [ python.fonttools python.brotli ])) ]; } ''
    cp -r ${./site} $out
    chmod u+w $out
    mkdir $out/fonts
    for font in Regular Bold Italic; do
      pyftsubset ${pkgs.courier-prime}/share/fonts/truetype/CourierPrime-$font.ttf \
        --unicodes=U+20-7E --text-file=<(cat ${./site}/*.html) \
        --flavor=woff2 --output-file=$out/fonts/CourierPrime-$font.woff2
    done
  '';
in
{
  imports = [ ./dns.nix ];

  config = lib.mkMerge [
    (lib.mkIf thisMachine.hermes.enable {
      # Its homepage and privacy policy, which Google wants before it lets
      # Hermes into my account for longer than a week.
      services.nginx = {
        enable = true;
        virtualHosts."bot.zebre.us" = {
          enableACME = true;
          forceSSL = true;
          root = site;
        };
      };

      age.secrets = {
        hermes_environment = { };
        hermes_matrix_environment = { };
        hermes_session_token = { };
        matrix-zebreus_inbox_token = { };
      };

      isocon.hermes = {
        # hermes binds :: for IPv6 only.
        tcpPorts = [{ inherit port; mode = "global"; ipv4 = false; ipv6 = true; }];
        # Also to matrix.zebre.us on this host, and to the monitoring's OTLP
        # receiver.
        outgoingTcpPorts = [
          { port = 443; local = true; }
          { port = 4318; local = true; internal = true; global = false; }
        ];
        persist = [{ path = "/var/lib/hermes"; backup = true; }];
        credentials = {
          environment = config.age.secrets.hermes_environment.path;
          matrix = config.age.secrets.hermes_matrix_environment.path;
          session_token = config.age.secrets.hermes_session_token.path;
          inbox = config.age.secrets.matrix-zebreus_inbox_token.path;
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
            # It looks for things to remember after every third message
            # instead of every tenth: I don't write it that often.
            settings.memory.nudge_interval = 3;
            # On Matrix, only its replies: not the lines it writes between tool
            # calls, and not the tool calls, which go to logs/tool_calls.log.
            settings.display.platforms.matrix = {
              interim_assistant_messages = false;
              tool_progress = "log";
            };
            # Of its background processes, only the ones that failed.
            settings.display.background_process_notifications = "error";
            # Longer tasks run in the background, and their results come as a
            # new message. Without the lines in between, the default would wait
            # for them within the turn.
            settings.delegation.gateway_mode = "background";
            # SOUL.md: Hermes' default, and when to delegate.
            hermesHomeFiles = { "SOUL.md" = ./SOUL.md; } // googleSkill;
            # The skill that reads my Signal and WhatsApp chats
            # (../matrix-zebreus/inbox.nix), read-only from its package.
            settings.skills.external_dirs = [ "${pkgs.inbox-hermes-skill}" ];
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
              # My DM with it, where cron jobs report.
              MATRIX_HOME_ROOM = "!v0-e27cIsAqRgQ_83D3uw3UdPCdjnctLFCdnGdqhXdo";
              # For the inbox skill, with INBOX_TOKEN from the credential inbox.
              INBOX_URL = "https://inbox.zebre.us";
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
          # Hermes' clock, and the times that the inbox skill shows, are mine.
          time.timeZone = "Europe/Berlin";
          systemd.services = lib.genAttrs [ "hermes-agent" "hermes-backend" ] (_: {
            serviceConfig = {
              EnvironmentFile = map (name: "/run/credentials/@system/${name}") [ "environment" "matrix" "inbox" ];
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
