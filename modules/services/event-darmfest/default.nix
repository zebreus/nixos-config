{ lib, config, ... }:
with lib;
let
  cfg = config.meta.self.event-darmfest;

  # The event is reachable under several base domains. Apps run inside the
  # container only on the canonical (primary) base domain; the other base domains
  # are served by the host and redirect to the primary (see the host nginx block
  # at the bottom). The subdomains below therefore always refer to the primary.
  primaryBaseDomain = cfg.primaryBaseDomain;
  secondaryBaseDomains = lib.filter (d: d != primaryBaseDomain) cfg.baseDomains;
  # Subdomain prefixes that every base domain exposes. Each one gets DNS records
  # and a secondary-base-domain -> primary redirect (see the host nginx block at
  # the bottom).
  subdomains = [ "www" "engel" "tickets" "pad" "wiki" ];

  engelDomain = "engel.${primaryBaseDomain}";
  ticketsDomain = "tickets.${primaryBaseDomain}";
  padDomain = "pad.${primaryBaseDomain}";
  wikiDomain = "wiki.${primaryBaseDomain}";

  # The guest's nginx serves every app vhost on this port. The host nginx
  # terminates TLS and reverse-proxies each domain to it, preserving the Host
  # header so it can route by server_name.
  internalPort = 28081;
  hedgedocPort = 23943;
  # Port of the static darmfest2000 website server (from the darmfest2000 flake
  # input), which serves the main site on the primary base domain's apex.
  websitePort = 28011;

  # They reach the guest as credentials. Services that systemd reads them for
  # (EnvironmentFile=, LoadCredential= with a path) take them from
  # /run/credentials/@system, the others get them with LoadCredential=.
  secrets = [
    # The himmel@darmfest.de mail account password (raw, no newline). Used by
    # engelsystem and mediawiki for SMTP. pretix uses the same account but
    # gets its password via the PRETIX_MAIL_PASSWORD env file below.
    "himmel_mail_password"
    # Holds pretix's secret env vars using the PRETIX_<SECTION>_<KEY>
    # pattern, e.g. PRETIX_MAIL_PASSWORD=...  Create/edit it with
    # `geheimnix edit pretix_extra_secrets`.
    "pretix_extra_secrets"
    "mediawiki_password"
  ];

  # Reverse-proxy a host vhost to the guest's internal nginx.
  proxyToContainer = {
    proxyPass = "http://[::1]:${toString internalPort}";
    proxyWebsockets = true;
    recommendedProxySettings = true;
  };

  # The fastcgi apps (engelsystem, mediawiki) get the real Host via fastcgi's
  # HTTP_HOST, but HTTPS/REQUEST_SCHEME come from this inner hop's $scheme (http,
  # since the host terminates TLS). Override them from the forwarded proto so PHP
  # detects https (secure cookies, https URL generation) instead of plain http.
  # Appended after the modules' `include fastcgi_params`, so it wins.
  fastcgiForwardScheme = ''
    fastcgi_param HTTPS $forwardedHttps if_not_empty;
    fastcgi_param REQUEST_SCHEME $http_x_forwarded_proto if_not_empty;
  '';
in
{
  imports = [ ./dns.nix ];

  config = mkIf cfg.enable {
    age.secrets = lib.genAttrs secrets (_: { });

    # The apps run in a gVisor sandbox.
    isocon.event-darmfest = {
      dns = true;
      tcpPorts = [{ port = internalPort; ipv4 = false; ipv6 = true; }];
      # Mail goes out through mail.zebre.us, on this host, with implicit TLS.
      outgoingTcpPorts = [{ port = 443; } { port = 465; local = true; }];
      persist = [
        # engelsystem's database
        { path = "/var/lib/mysql"; backup = true; }
        # pretix's and mediawiki's databases
        { path = "/var/lib/postgresql"; backup = true; }
        # Uploaded media, and Django's secret key in .secret
        { path = "/var/lib/pretix"; backup = true; }
        # Uploads and $wgSecretKey in secret.key
        { path = "/var/lib/mediawiki"; backup = true; }
        # SQLite database and uploads
        { path = "/var/lib/hedgedoc"; backup = true; }
        # Sessions, cache and celery's queue
        { path = "/var/lib/redis-pretix"; }
      ];
      credentials = lib.genAttrs secrets (secret: config.age.secrets.${secret}.path);
      config = { config, pkgs, lib, ... }: {
        # Not the host's: it decides the versions of postgresql and mariadb and so
        # of their data directories.
        system.stateVersion = "26.05";

        # Main darmfest website, served on the primary base domain's apex. It only
        # listens on localhost; the host nginx terminates TLS and proxies to it
        # through the container's internal nginx.
        services.darmfest2000 = {
          enable = true;
          host = "::1";
          port = websitePort;
        };
        # Its RootDirectory= needs mount_setattr(), which gVisor doesn't have.
        # The rest of the unit's sandbox works.
        systemd.services.darmfest2000.confinement.enable = lib.mkForce false;

        services.mysql = {
          enable = true;
          package = pkgs.mariadb;
          # engelsystem connects over the local unix socket, so there is no need
          # for a TCP listener at all (socket-only).
          settings.mysqld.skip-networking = true;
        };

        systemd.services.engelsystem-init.serviceConfig.LoadCredential = [ "himmel_mail_password" ];
        services.engelsystem = {
          enable = true;
          settings = {
            autoarrive = true;
            # Canonical external URL. engelsystem builds asset/link URLs from this
            # (config('url')); without it it falls back to the request scheme, which
            # is http here (the host terminates TLS), producing http:// asset URLs
            # that the browser blocks as mixed content on the https page.
            url = "https://${engelDomain}";
            database = {
              database = "engelsystem";
              username = "engelsystem";
              # Connect over the local MariaDB unix socket. The engelsystem DB user
              # authenticates via unix_socket auth (services.mysql.ensureUsers),
              # matching the engelsystem service user, so no password is needed.
              # This must be set explicitly: engelsystem's Illuminate bootstrap
              # defaults the DB host to "" when unset, producing an invalid DSN
              # (mysql:host=;dbname=...) and a 500 on every request.
              unix_socket = "/run/mysqld/mysqld.sock";
            };
            default_locale = "de_DE";
            email = {
              driver = "smtp";
              from = {
                address = "himmel@darmfest.de";
                name = "Darmfest Engelsystem";
              };
              host = "mail.zebre.us";
              password = {
                _secret = "/run/credentials/engelsystem-init.service/himmel_mail_password";
              };
              port = 465;
              username = "himmel@darmfest.de";
            };
            maintenance = false;
            min_password_length = 6;
          };
          domain = engelDomain;
        };

        # pretix requires PostgreSQL (it sets up services.postgresql itself via
        # database.createLocally) and Redis (services.redis.servers.pretix), both
        # of which run alongside the MySQL used by engelsystem. It registers its
        # own nginx vhost (keyed by nginx.domain).
        services.pretix = {
          enable = true;
          # Plugins force a source build. Its test suite is slow under emulation so we disable it.
          # The module wraps the package in toPythonModule, which changes its hash
          # (pythonMetadataCheckHook), so wrap it here too to only build it once.
          package = with pkgs.pretix; python.pkgs.toPythonModule (overrideAttrs { doInstallCheck = false; });
          gunicorn.extraArgs = [
            "--name=pretix"
            "--workers=8"
          ];
          nginx.enable = true;
          nginx.domain = ticketsDomain;
          settings = {
            pretix = {
              instance_name = ticketsDomain;
              registration = true;
              url = "https://${ticketsDomain}";
            };
            mail = {
              from = "himmel@darmfest.de";
              host = "mail.zebre.us";
              port = 465;
              tls = false;
              ssl = true;
              user = "himmel@darmfest.de";
              admins = "pretix-bugs@darmfest.de";
            };
          };
          # The mail password (and any other secrets) come from this env file
          # using pretix's PRETIX_<SECTION>_<KEY> pattern, e.g.
          # PRETIX_MAIL_PASSWORD=...
          environmentFile = "/run/credentials/@system/pretix_extra_secrets";
          plugins = with config.services.pretix.package.plugins; [
            pages
            passbook
          ];
        };

        systemd.services.mediawiki-init.serviceConfig.LoadCredential = [ "mediawiki_password" ];
        # php-fpm's workers read it as mediawiki, but php-fpm's own credentials
        # would be root's.
        systemd.services.systemd-tmpfiles-setup.serviceConfig.LoadCredential = [ "himmel_mail_password" ];
        systemd.tmpfiles.rules = [ "f^ /run/mediawiki-smtp-password 0400 mediawiki - - himmel_mail_password" ];
        services.mediawiki = {
          enable = true;
          # Prior to NixOS 24.05, there is a admin name bug that prevents using spaces in the mediawiki name https://github.com/NixOS/nixpkgs/issues/298902
          name = "Darmfest Wiki";
          url = "https://${wikiDomain}";
          webserver = "nginx";
          nginx = {
            hostName = "${wikiDomain}";
          };
          database.type = "postgres";

          skins = {
            Citizen = pkgs.fetchzip {
              url = "https://github.com/StarCitizenTools/mediawiki-skins-Citizen/archive/refs/tags/v3.5.0.zip";
              sha256 = "sha256-uW22eaXJ8ZHbKHVV4msth+V1VrfoPGseez2jg8f4Vo0=";
            };
          };
          # Initial admin account is "admin"; its password is the contents of the
          # mediawiki_password secret. Change it after first login.
          passwordFile = "/run/credentials/mediawiki-init.service/mediawiki_password";
          extraConfig = ''
            # Anonymous users may edit existing pages but not create new ones.
            $wgGroupPermissions['*']['edit'] = true;
            $wgGroupPermissions['*']['createpage'] = false;
            $wgGroupPermissions['*']['createtalk'] = false;
            $wgPasswordSender = 'himmel@darmfest.de';
            $wgEmergencyContact = 'himmel@darmfest.de';

            $wgSMTP = [
                'host'      => 'tls://mail.zebre.us', // could also be an IP address. Where the SMTP server is located. If using SSL or TLS, add the prefix "ssl://" or "tls://".
                'IDHost'    => '${wikiDomain}',      // Generally this will be the domain name of your website (aka mywiki.org)
                'localhost' => '${wikiDomain}',      // Same as IDHost above; required by some mail servers
                'port'      => 465,                // Port to use when connecting to the SMTP server
                'auth'      => true,               // Should we use SMTP authentication (true or false)
                'username'  => 'himmel@darmfest.de',     // Username to use for SMTP authentication (if being used)
                'password'  => file_get_contents('/run/mediawiki-smtp-password')       // Password to use for SMTP authentication (if being used)
            ];

            $wgDefaultSkin = 'citizen';

            # Anti-spam captcha (ConfirmEdit is loaded via the `extensions` attr).
            wfLoadExtension('ConfirmEdit/QuestyCaptcha');
            $wgCaptchaClass = 'QuestyCaptcha';
            # The previous question ('Where is the darmfest not happening') was
            # solved by spambots and is burned — assume it sits in captcha-solver
            # databases. Rotate these whenever bot registrations resume.
            $wgCaptchaQuestions = [
                'Welcher HTTP-Statuscode ist das Motto des Darmfest 2000 (nur die Zahl)' => '307',
                'Wie viele kostenlose Tickets gab es für das Darmfest 2000 (nur die Zahl)' => '20',
                'Wie heißt das koffein- und alkoholhaltige Getränk an der Bar des Darmfests' => 'tschunk',
            ];
            $wgCaptchaTriggers['createaccount'] = true;
            $wgCaptchaTriggers['badlogin']      = true;
            $wgCaptchaTriggers['sendemail']     = true;
            $wgCaptchaTriggers['edit']          = true;
            $wgCaptchaTriggers['addurl']        = true;
            # A confirmed email address is the trust signal that lifts the edit
            # captcha: unconfirmed accounts are captcha'd like anonymous
            # editors. (Sysops skip captchas by default, so Admin needs no
            # email.)
            $wgAutopromote['emailconfirmed'] = APCOND_EMAILCONFIRMED;
            $wgGroupPermissions['emailconfirmed']['skipcaptcha'] = true;
            $wgGroupPermissions['autoconfirmed']['skipcaptcha'] = true;

            # MediaWiki's autoconfirm thresholds default to 0/0, so every freshly
            # registered account would be instantly autoconfirmed — and therefore
            # skipcaptcha. Require account age AND edits before that trust applies.
            $wgAutoConfirmAge = 4 * 86400;
            $wgAutoConfirmCount = 5;
            # SEO spambots write backlinks onto their own user page right after
            # registration; reserve user-page editing for autoconfirmed.
            $wgGroupPermissions['*']['editmyuserpage'] = false;
            $wgGroupPermissions['autoconfirmed']['editmyuserpage'] = true;

            # The wiki only sends account-service mail (email confirmation,
            # password reset); user-to-user email is disabled.
            $wgEmailAuthentication = true;
            $wgEnableUserEmail = false;

            # Uploads and page moves are spam/vandalism vectors with no use
            # for fresh accounts; reserve them for autoconfirmed.
            $wgGroupPermissions['user']['upload'] = false;
            $wgGroupPermissions['user']['reupload'] = false;
            $wgGroupPermissions['user']['move'] = false;
            $wgGroupPermissions['autoconfirmed']['upload'] = true;
            $wgGroupPermissions['autoconfirmed']['reupload'] = true;
            $wgGroupPermissions['autoconfirmed']['move'] = true;

            $wgRateLimits['createaccount']['ip'] = [ 5, 86400 ];
            $wgRateLimits['sendemail']['ip']     = [ 5, 86400 ];
          '';

          extensions = {
            # some extensions are included and can enabled by passing null
            VisualEditor = null;
            # Official MediaWiki anti-spam captcha extension (bundled in core).
            # Configured as QuestyCaptcha in extraConfig above.
            ConfirmEdit = null;
          };
        };

        services.hedgedoc = {
          enable = true;
          settings.domain = padDomain;
          settings.port = hedgedocPort;
          settings.host = "127.0.0.1"; # only the container nginx talks to hedgedoc
          settings.protocolUseSSL = true; # TLS is terminated by the host nginx
          settings.allowOrigin = [
            "localhost"
            padDomain
          ];
          settings.allowEmailRegister = true;
          settings.email = true;
          settings.allowAnonymous = true;
          settings.allowAnonymousEdits = true;
          settings.allowFreeURL = true;
        };

        # The container's nginx serves all app vhosts on a single internal port.
        # The engelsystem, pretix and mediawiki modules register their own vhosts
        # (keyed by their domain); defaultListen makes every vhost listen on the
        # internal port without TLS, so the host can reverse-proxy by Host header.
        services.nginx = {
          enable = true;
          defaultListen = [{ addr = "[::]"; port = internalPort; }];
          # Without it, nginx turns relative redirects (e.g. MediaWiki's "/" ->
          # "/wiki/") into absolute ones with the internal port.
          commonHttpConfig = ''
            absolute_redirect off;
            # Derive an HTTPS on/off flag from the proto the host forwarded, for
            # the fastcgi apps below (see fastcgiForwardScheme).
            map $http_x_forwarded_proto $forwardedHttps {
              https on;
              default "";
            }
          '';
          virtualHosts = {
            # Main darmfest website on the primary base domain's apex.
            "${primaryBaseDomain}".locations."/" = {
              proxyPass = "http://[::1]:${toString websitePort}";
              recommendedProxySettings = true;
              proxyWebsockets = true;
            };
            # hedgedoc is not served by its own module's nginx, so proxy it here.
            # It additionally needs WebSocket support for socket.io.
            "${padDomain}".locations."/" = {
              proxyPass = "http://127.0.0.1:${toString hedgedocPort}";
              recommendedProxySettings = true;
              proxyWebsockets = true;
            };
            # engelsystem and mediawiki register their own fastcgi vhosts; append
            # the forwarded scheme to their php locations (keys mirror those
            # modules) so PHP sees https rather than this inner hop's http.
            "${engelDomain}".locations."~ \\.php$".extraConfig =
              lib.mkAfter fastcgiForwardScheme;
            "${wikiDomain}".locations."~ ^/w/(index|load|api|thumb|opensearch_desc|rest|img_auth)\\.php$".extraConfig =
              lib.mkAfter fastcgiForwardScheme;
          };
        };
      };
    };

    # Host nginx: terminate TLS for every public domain and reverse-proxy to the
    # container's internal nginx. The apps only exist on the primary base domain;
    # the same subdomains on every secondary base domain 301-redirect to the
    # primary (none of these apps can serve more than one canonical domain).
    services.nginx = {
      enable = true;
      virtualHosts = lib.mkMerge ([
        # Primary base domain: actually serve the apps.
        {
          # Apex of the primary base domain: the main darmfest website.
          "${primaryBaseDomain}" = {
            enableACME = true;
            forceSSL = true;
            locations."/" = proxyToContainer;
          };
          "www.${primaryBaseDomain}" = {
            enableACME = true;
            forceSSL = true;
            locations."/".extraConfig = ''
              return 301 $scheme://${primaryBaseDomain}$request_uri;
            '';
          };
          "${engelDomain}" = {
            enableACME = true;
            forceSSL = true;
            extraConfig = ''
              proxy_hide_header 'Content-Security-Policy';
              proxy_hide_header 'X-Frame-Options';
              add_header Content-Security-Policy "frame-ancestors *;" always;
              add_header X-Frame-Options "";
            '';
            locations."/" = proxyToContainer;
          };
          "${wikiDomain}" = {
            enableACME = true;
            forceSSL = true;
            locations."/" = proxyToContainer;
          };
          "${ticketsDomain}" = {
            enableACME = true;
            forceSSL = true;
            # Redirect to /darmfest-orga/darmfest2000
            locations."= /".extraConfig = ''
              return 302 $scheme://${ticketsDomain}/darmfest-orga/darmfest2000;
            '';
            locations."/" = proxyToContainer;
          };
          "${padDomain}" = {
            enableACME = true;
            forceSSL = true;
            locations."/" = proxyToContainer;
          };
        }
      ] ++ (
        # Secondary base domains: redirect both the apex and every subdomain to
        # the matching name on the primary base domain, preserving the path.
        lib.concatMap
          (base: builtins.map
            (name: {
              "${name}" = {
                enableACME = true;
                forceSSL = true;
                locations."/".extraConfig = ''
                  return 301 $scheme://${lib.replaceStrings [ base ] [ primaryBaseDomain ] name}$request_uri;
                '';
              };
            })
            ([ base ] ++ (builtins.map (sub: "${sub}.${base}") subdomains)))
          secondaryBaseDomains
      ));
    };
  };
}
