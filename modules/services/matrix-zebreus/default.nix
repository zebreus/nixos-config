{ lib, config, pkgs, ... }:

with lib;
let
  cfg = config.meta.self.matrixZebreus;
  inherit (cfg) baseDomain;
  elementDomain = "element.${baseDomain}";
  adminDomain = "admin.${baseDomain}";
  synapseDomain = "matrix.${baseDomain}";
  clientConfig."m.homeserver".base_url = "https://${synapseDomain}";
  serverConfig."m.server" = "${synapseDomain}:443";
  mkWellKnown = data: ''
    default_type application/json;
    add_header Access-Control-Allow-Origin *;
    return 200 '${builtins.toJSON data}';
  '';
  branded-element-web = pkgs.element-web.override {
    conf = {
      show_labs_settings = true;
      default_theme = "dark";
      default_server_config = clientConfig;
      brand = "zebre.us";
      permalink_prefix = "https://element.zebre.us";
    };
  };
  synapse-admin = pkgs.ketesa.withConfig {
    restrictBaseUrl = [
      "https://${synapseDomain}"
    ];
  };
  # My Signal and WhatsApp chats, bridged to @inbox alone, so they don't show
  # up in my own account. Hermes reads them there, through ./inbox.nix, which
  # also links them.
  bridges = {
    signal = 29328;
    whatsapp = 29318;
  };
  bridge = name: port: {
    enable = true;
    # libolm is marked insecure, and the bridged rooms aren't encrypted anyway.
    package = pkgs."mautrix-${name}".override { withGoolm = true; };
    settings = {
      homeserver.address = "http://[::1]:18008";
      # Not [::1]: Synapse can't send to IPv6 addresses in an appservice's URL.
      # On all of the guest's addresses for the host's nginx, which serves the
      # provisioning API.
      appservice = {
        address = "http://127.0.0.1:${toString port}";
        hostname = "0.0.0.0";
      };
      bridge = {
        permissions = {
          "*" = "block";
          "@inbox:${baseDomain}" = "user";
        };
        relay.enabled = false;
        # For the inbox's /people, with ghost_extra_profile_info.
        phone_numbers_in_profile = true;
      };
      matrix = {
        # The rooms stay on this server.
        federate_rooms = false;
        # The people's phone numbers and what they say about themselves, as
        # custom profile fields of their ghosts. Only for those that are logged
        # in here, see the profile settings of Synapse and nginx below.
        ghost_extra_profile_info = true;
      };
      # A new one at each start, which nobody needs: ./inbox.nix logs in to the
      # provisioning API with @inbox's Matrix token.
      provisioning.shared_secret = "generate";
      # All that the network hands out, at once: Synapse can't take older
      # messages later, and the bridges drop what they don't send on.
      backfill = {
        enabled = true;
        max_initial_messages = 1000000;
        max_catchup_messages = 1000000;
      };
    } // optionalAttrs (name == "whatsapp") {
      network = {
        # All of the history instead of 3 months, as far as the phone hands it
        # out. The bridge only sends the limits along when all are set, and the
        # phone then stops at a year. 10240 is whatsmeow's own quota.
        history_sync = {
          request_full_sync = true;
          full_sync_config = {
            days_limit = 36500;
            size_mb_limit = 10240;
            storage_quota_mb = 10240;
          };
        };
        # The names that people give themselves, without " (WA)": the inbox
        # tells the networks apart.
        displayname_template = ''{{or .BusinessName .PushName .Phone .RedactedPhone "Unknown user"}}'';
      };
    };
  };
in
{
  imports = [ ./dns.nix (import ./inbox.nix bridges) ];

  config = mkIf cfg.enable {
    age.secrets = {
      coturn_static_auth_secret = { };
      matrix-zebreus_registration_shared_secret = { };
    };

    # Synapse, its database and the nginx for element and synapse-admin run in
    # a gVisor sandbox. The host's nginx proxies to them over IPv6.
    isocon.matrix-zebreus = {
      tcpPorts = map (port: { inherit port; ipv4 = false; ipv6 = true; }) [ 18008 18009 18010 ]
        ++ map (port: { inherit port; }) (attrValues bridges);
      # Federation goes to whatever port the other server chooses, and to
      # wirs.ing on this host on 443.
      outgoingTcpPorts = [{ port = "1-65535"; } { port = 443; local = true; global = false; }];
      persist = [
        # The signing key and the media.
        { path = "/var/lib/matrix-synapse"; backup = true; }
        { path = "/var/lib/postgresql"; backup = true; }
        # The bridges' logins to Signal and WhatsApp.
        { path = "/var/lib/mautrix-signal"; backup = true; }
        { path = "/var/lib/mautrix-whatsapp"; backup = true; }
      ];
      credentials = {
        turn = config.age.secrets.coturn_static_auth_secret.path;
        registration = config.age.secrets.matrix-zebreus_registration_shared_secret.path;
      };
      config = {
        # Not the host's: it decides the version of postgresql and so of its
        # data directory.
        system.stateVersion = "26.05";
        systemd.services = {
          matrix-synapse.serviceConfig.LoadCredential = [ "turn" "registration" ];
        } // mapAttrs' (name: _: nameValuePair "mautrix-${name}" {
          # Only while Synapse runs: the networks keep what comes meanwhile,
          # where a bridge without Synapse would lose it.
          bindsTo = [ "matrix-synapse.service" ];
          upheldBy = [ "matrix-synapse.service" ];
        }) bridges;
        services = {
          postgresql = {
            enable = true;
            initialScript = pkgs.writeText "synapse-init.sql" ''
              CREATE ROLE "matrix-synapse" WITH LOGIN PASSWORD 'synapse';
              CREATE DATABASE "matrix-synapse" WITH OWNER "matrix-synapse"
                TEMPLATE template0
                LC_COLLATE = "C"
                LC_CTYPE = "C";
            '';
          };
          matrix-synapse = {
            enable = true;
            settings = {
              server_name = baseDomain;
              public_baseurl = "https://${synapseDomain}";
              listeners = [
                {
                  port = 18008;
                  bind_addresses = [ "::" ];
                  type = "http";
                  tls = false;
                  x_forwarded = true;
                  resources = [{
                    names = [ "client" "federation" ];
                    compress = true;
                  }];
                }
              ];
              max_upload_size = "500M";
              # Deleted and disappeared messages stay in the database, where
              # admins can still read them (MSC2815): the inbox reads those
              # that were gone before it saw them. Forever would be null, but
              # the module drops nulls.
              redaction_retention_period = "1000y";
              experimental_features.msc2815_enabled = true;
              # The bridged people's profiles have their phone numbers and what
              # they say about themselves: not for everyone on the internet. The
              # users here are all mine.
              require_auth_for_profile_requests = true;

              turn_uris = [ "turn:turn.${config.meta.services.turn.baseDomain}:3478?transport=udp" "turn:turn.${config.meta.services.turn.baseDomain}:3478?transport=tcp" ];
              turn_shared_secret_path = "/run/credentials/matrix-synapse.service/turn";
              turn_user_lifetime = "1h";

              registration_shared_secret_path = "/run/credentials/matrix-synapse.service/registration";
            };
          };
          nginx = {
            enable = true;
            # The host's nginx passes redirects on unchanged, so they can't
            # name the guest's port.
            appendHttpConfig = "absolute_redirect off;";
            virtualHosts = {
              ${elementDomain} = {
                listen = [{ port = 18009; addr = "[::]"; }];
                root = branded-element-web;
              };
              ${adminDomain} = {
                listen = [{ port = 18010; addr = "[::]"; }];
                root = synapse-admin;
              };
            };
          };
        } // mapAttrs' (name: port: nameValuePair "mautrix-${name}" (bridge name port)) bridges;
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts = {
        ${baseDomain} = {
          enableACME = true;
          forceSSL = true;
          locations = {
            "= /.well-known/matrix/server".extraConfig = mkWellKnown serverConfig;
            "= /.well-known/matrix/client".extraConfig = mkWellKnown clientConfig;
            # Where CalDAV and CardDAV clients look for the mail server (RFC 6764).
            "= /.well-known/caldav".return = "301 https://mail.${config.meta.services.mail.baseDomain}/.well-known/caldav";
            "= /.well-known/carddav".return = "301 https://mail.${config.meta.services.mail.baseDomain}/.well-known/carddav";
            "/.well-known".extraConfig = ''
              try_files $uri $uri/ =404;
            '';
            "/".extraConfig = ''
              return 301 $scheme://${elementDomain}$request_uri;
            '';
          };
        };
        ${synapseDomain} = {
          enableACME = true;
          forceSSL = true;
          # Forward all Matrix API calls to the synapse Matrix homeserver. A trailing slash
          # *must not* be used here.
          locations = {
            "/_matrix".proxyPass = "http://[::1]:18008";
            # The bridged people's profiles aren't for other servers either
            # (require_auth_for_profile_requests above). Synapse has no setting
            # for this that leaves them my own profile.
            "= /_matrix/federation/v1/query/profile" = {
              proxyPass = "http://[::1]:18008";
              extraConfig = ''
                if ($arg_user_id ~ "^(@|%40)(${concatStringsSep "|" (attrNames bridges)})") {
                  return 403;
                }
              '';
            };
            # Forward requests for e.g. SSO and password-resets.
            "/_synapse/client".proxyPass = "http://[::1]:18008";
            "/_synapse/admin" = {
              proxyPass = "http://[::1]:18008";
              extraConfig = ''
                allow ::1;
                allow 127.0.0.1;
                allow fe80::/64;
                allow 192.168.178.0/24;
                allow 2a03:4000:20:19d::/64;
                allow 159.195.88.96/32;
                deny all;
              '';
            };
            "/" = {
              proxyPass = "http://[::1]:18010";
              proxyWebsockets = true;
              recommendedProxySettings = true;
            };
          } // mapAttrs'
            (name: port: nameValuePair "/_matrix/provision/${name}/" {
              proxyPass = "http://127.0.0.1:${toString port}/_matrix/provision/";
              # For ./inbox.nix, whose connections come from this host's addresses.
              # It waits for the next step of a login, like a scanned QR code,
              # for minutes.
              extraConfig = ''
                allow ${config.meta.self.staticIp4};
                allow ${config.meta.self.staticIp6};
                deny all;
                proxy_read_timeout 30m;
              '';
            })
            bridges;
        };
        ${elementDomain} = {
          enableACME = true;
          forceSSL = true;
          locations."/" = {
            proxyPass = "http://[::1]:18009";
            proxyWebsockets = true;
            recommendedProxySettings = true;
          };
        };
      };
    };
  };
}
