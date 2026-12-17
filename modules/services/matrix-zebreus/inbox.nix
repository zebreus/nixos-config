# Archives the chats that the bridges deliver to @inbox (./default.nix) for
# Hermes, and links Signal and WhatsApp on a web page: github:zebreus/inbox.
# Takes the bridges, by name.
bridges:
{ config, lib, pkgs, ... }:
let
  cfg = config.meta.self.matrixZebreus;
  port = 18011;
in
{
  config = lib.mkIf cfg.enable {
    age.secrets = {
      matrix-zebreus_inbox_password = { };
      matrix-zebreus_inbox_token = { };
      matrix-zebreus_inbox_htpasswd.owner = "nginx";
      matrix-zebreus_inbox_login_hash = { };
    };

    # The inbox's compiled dependencies, which the garbage collection would
    # delete: each deploy that changes the inbox would build them again, on
    # this small server.
    system.extraDependencies = [ pkgs.inbox.cargoArtifacts ];

    isocon.inbox = {
      tcpPorts = [{ inherit port; ipv4 = false; ipv6 = true; }];
      # Synapse and the bridges, through the host's nginx.
      outgoingTcpPorts = [{ port = 443; local = true; global = false; }];
      persist = [{ path = "/var/lib/inbox"; backup = true; }];
      credentials = {
        password = config.age.secrets.matrix-zebreus_inbox_password.path;
        token = config.age.secrets.matrix-zebreus_inbox_token.path;
        page-password-hash = config.age.secrets.matrix-zebreus_inbox_login_hash.path;
      };
      config.services.inbox = {
        enable = true;
        homeserver = "https://matrix.${cfg.baseDomain}";
        userId = "@inbox:${cfg.baseDomain}";
        listen = "[::]:${toString port}";
        bridges = lib.mapAttrs (name: _: "https://matrix.${cfg.baseDomain}/_matrix/provision/${name}") bridges;
        passwordFile = "/run/credentials/@system/password";
        pagePasswordHashFile = "/run/credentials/@system/page-password-hash";
        environmentFile = "/run/credentials/@system/token";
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
