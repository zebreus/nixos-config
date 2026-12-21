# Lets a Stalwart account send as a Gmail address, through the Gmail API with
# only the gmail.send scope, so that the server can't read the Gmail account.
# Stalwart hands the account's mails from the address to the bridge
# (./src/main.rs) in an MTA hook, instead of queueing them.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.gmail-send;
  inherit (lib) mkOption types;
  # The account's mails from the address.
  fromGmail = "authenticated_as == '${cfg.account}' && sender == '${cfg.address}'";
in
{
  options.services.gmail-send = {
    enable = lib.mkEnableOption "sending as a Gmail address from a Stalwart account";

    # From the overlay in flake.nix.
    package = lib.mkPackageOption pkgs "gmail-send" { };

    account = mkOption {
      type = types.str;
      example = "alice@example.org";
      description = "The Stalwart account, by its login, that may send as the address.";
    };

    address = mkOption {
      type = types.str;
      example = "alice@gmail.com";
      description = "The Gmail address, in lower case.";
    };

    credentials = mkOption {
      type = types.str;
      description = ''
        A file, or the name of a system credential, with the JSON that
        `gmail-send authorize <client file>` prints.
      '';
    };

    listen = mkOption {
      type = types.str;
      default = "127.0.0.1:8081";
      description = "Where Stalwart reaches the bridge.";
    };

    api = mkOption {
      type = types.str;
      default = "https://gmail.googleapis.com";
      description = "The Gmail API.";
    };

    metrics = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://collector:4318/v1/metrics";
      description = ''
        An OpenTelemetry collector's OTLP/HTTP endpoint for metrics, which gets
        them every minute: `gmail_send_mails_total` by result, and
        `gmail_send_token_refreshed_seconds`, when the bridge last got an
        access token, which it tries every hour.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.stalwart.provision = {
      singletons.MtaStageAuth.mustMatchSender = {
        match = [{ "if" = fromGmail; "then" = "false"; }];
        "else" = "true";
      };
      objects.MtaHook = {
        reconcile = true;
        match = [ "url" ];
        objects.gmail-send = {
          url = "http://${cfg.listen}/";
          enable."else" = fromGmail;
          # Above the bridge's timeouts for its two requests to Google, after
          # which it answers with a temporary error: a client that gets none
          # sends the mail again, although Gmail may have sent it.
          timeout = 150 * 1000;
        };
      };
    };

    users.users.gmail-send = {
      isSystemUser = true;
      group = "gmail-send";
    };
    users.groups.gmail-send = { };

    systemd.services.gmail-send = {
      description = "Sending through the Gmail API for Stalwart";
      wantedBy = [ "multi-user.target" ];
      environment = {
        GMAIL_SEND_LISTEN = cfg.listen;
        GMAIL_SEND_API = cfg.api;
      } // lib.optionalAttrs (cfg.metrics != null) {
        GMAIL_SEND_METRICS = cfg.metrics;
      };
      serviceConfig = {
        ExecStart = lib.getExe cfg.package;
        User = "gmail-send";
        Group = "gmail-send";
        LoadCredential = "credentials:${cfg.credentials}";
        Restart = "always";
        RestartSec = 5;

        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
        UMask = "0077";
      };
    };
  };
}
