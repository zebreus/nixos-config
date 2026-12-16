{ lib, config, ... }:
let
  cfg = config.meta.self.mail;
  inherit (cfg) baseDomain;
  mailFqdn = "mail.${baseDomain}";
  certDirectory = config.security.acme.certs.${mailFqdn}.directory;
  monitoring = config.meta.machines.${config.meta.services.monitoring.host};

  # The mail domains, each with the secret of its DKIM key.
  dkimKeys = lib.genAttrs [ baseDomain config.meta.infraDomain "darmfest.de" ]
    (domain: "${builtins.replaceStrings [ "." "-" ] [ "_" "_" ] domain}_dkim_rsa")
  // lib.listToAttrs (map (machine: lib.nameValuePair machine.fqdn "${machine.name}_dkim_rsa") config.meta.managedMachines);

  # The accounts, each with the secret of the hash of its first password. An
  # account also gets the mail to the other addresses of its catchAll
  # domains, and may send from them.
  accounts = {
    "lennart@${baseDomain}" = {
      passwordHash = "lennart_mail_passwordhash";
      aliases = [ "postmaster@${baseDomain}" "dmarc-reports@${baseDomain}" "abuse@${baseDomain}" ];
      catchAll = [ baseDomain config.meta.infraDomain ];
    };
    "himmel@darmfest.de" = {
      passwordHash = "himmel_mail_passwordhash";
      aliases = [ ];
      catchAll = [ "darmfest.de" ];
    };
    ${feedsAccount} = {
      passwordHash = "feeds_mail_passwordhash";
      aliases = [ ];
      catchAll = [ ];
    };
  } // lib.listToAttrs (map
    (machine: lib.nameValuePair "root@${machine.fqdn}" {
      passwordHash = "${machine.name}_mail_passwordhash";
      aliases = [ ];
      # For all users at the machine.
      catchAll = [ machine.fqdn ];
    })
    config.meta.managedMachines);
  passwordHashes = lib.mapAttrsToList (_: account: account.passwordHash) accounts;
  catchAlls = lib.concatMapAttrs (address: account: lib.genAttrs account.catchAll (_: address)) accounts;

  # Calendars of feedsAccount that a job fills from ICS feeds every hour, by
  # their name in the URL, because Stalwart can't subscribe to feeds. The URLs
  # go through the shell. feedsAccount shares them read-only with the readers.
  feedsAccount = "feeds@${baseDomain}";
  feedsReaders = [ "lennart@${baseDomain}" ];
  calendarFeeds = {
    chaos-darmstadt = {
      displayName = "Chaos Darmstadt";
      url = "https://api.chaos-darmstadt.de/public.ics";
    };
    # The legal holidays in Hesse. The API gives at most 1095 days at once.
    feiertage = {
      displayName = "Feiertage Hessen";
      url = "https://openholidaysapi.org/PublicHolidays?countryIsoCode=DE&subdivisionCode=DE-HE&languageIsoCode=DE&validFrom=$(date -I -d -6months)&validTo=$(date -I -d +2years)";
    };
  };

  maxMessageSize = (2048 + 50) * 1024 * 1024; # 2 GiB + 50 MiB
  # JMAP, CalDAV, CardDAV and the web interface, behind nginx.
  httpPort = 8080;
in
{
  config = lib.mkIf cfg.enable {
    age.secrets = lib.genAttrs ([ "stalwart_admin_password" "feeds_mail_password" ] ++ lib.attrValues dkimKeys ++ passwordHashes) (_: { });

    # Stalwart in a gVisor sandbox.
    isocon.mail = {
      tcpPorts = map (port: { inherit port; mode = "global"; ipv6 = true; }) [ 25 465 993 ]
        ++ [{ port = httpPort; }];
      # SMTP to other servers, HTTPS for the spam filter's rules and the
      # calendar feeds, Pyzor, and the monitoring's OTLP receiver.
      outgoingTcpPorts = [
        { port = 25; }
        { port = 443; }
        { port = 4318; local = true; internal = true; global = false; }
      ];
      outgoingUdpPorts = [{ port = 24441; }];
      # Paused while it's backed up, which its RocksDB recovers from.
      persist = [{ path = "/var/lib/stalwart"; backup = true; }];
      credentials = {
        admin = config.age.secrets.stalwart_admin_password.path;
        calendar_feeds = config.age.secrets.feeds_mail_password.path;
        tls_cert = "${certDirectory}/fullchain.pem";
        tls_key = "${certDirectory}/key.pem";
      } // lib.genAttrs (lib.attrValues dkimKeys ++ passwordHashes) (secret: config.age.secrets.${secret}.path);
      config = { config, pkgs, ... }:
        let
          variant = type: value: { "@type" = type; } // value;
          # A file of the credentials above.
          file = credential: variant "File" { filePath = "/run/credentials/stalwart.service/${credential}"; };
          # Plan IDs, which other objects refer to with #<id>.
          id = kind: name: "${kind}-${builtins.replaceStrings [ "." "@" ] [ "-" "-" ] name}";
          domainId = domain: "#${id "domain" domain}";
          addressFields = address:
            let parts = lib.splitString "@" address;
            in { name = lib.head parts; domainId = domainId (lib.last parts); };
          url = "http://127.0.0.1:${toString httpPort}";
          calendarUrl = name: "${url}/dav/cal/${lib.escapeURL feedsAccount}/${name}/";
          readAces = lib.concatMapStrings (reader: "<ace><principal><href>/dav/pal/${lib.escapeURL reader}/</href></principal><grant><privilege><read/></privilege></grant></ace>") feedsReaders;
        in
        {
          services.stalwart = {
            enable = true;
            package = pkgs.stalwart_1;
            stateVersion = "26.11";
            url = "https://${mailFqdn}";
            # For the provisioning, with the password from the credential of
            # the same name.
            admin = {
              enable = true;
              username = "admin";
            };
            # What the container gets, for the files below.
            credentials = lib.genAttrs ([ "tls_cert" "tls_key" ] ++ lib.attrValues dkimKeys) (credential: "/run/credentials/@system/${credential}");
            provision = {
              enable = true;
              urls = [ url ];
              singletons = {
                SystemSettings = {
                  defaultHostname = mailFqdn;
                  defaultDomainId = domainId baseDomain;
                  defaultCertificateId = "#certificate";
                };
                Http.clientIpSource = "xForwardedFor";
                MtaStageAuth.mustMatchSender = {
                  match = lib.mapAttrsToList
                    (address: account: {
                      "if" = "authenticated_as == '${address}' && (${lib.concatMapStringsSep " || " (domain: "sender_domain == '${domain}'") account.catchAll})";
                      "then" = "false";
                    })
                    (lib.filterAttrs (_: account: account.catchAll != [ ]) accounts);
                  "else" = "true";
                };
                MtaStageData.maxMessageSize."else" = toString maxMessageSize;
                Email = {
                  inherit maxMessageSize;
                  maxAttachmentSize = maxMessageSize;
                  # The names from before Stalwart, which the clients use.
                  defaultFolders = lib.mapAttrs (_: name: { inherit name; }) {
                    trash = "Trash";
                    junk = "Junk";
                    drafts = "Drafts";
                    sent = "Sent";
                    archive = "Archive";
                  };
                };
                # Trash and junk stay until they're deleted, as before.
                DataRetention.expungeTrashAfter = null;
                Metrics.openTelemetry = variant "Http" { url = "http://[${monitoring.antibuildingIp6}]:4318"; };
                # The rules from nixpkgs instead of GitHub's latest, which
                # stalwart-provision-finish loads.
                SpamSettings.spamFilterRulesUrl = "file://${config.services.stalwart.package.spam-filter}/spam-filter-rules.json.gz";
              };
              objects = {
                # The web interface from nixpkgs instead of GitHub's latest.
                Application = {
                  match = [ "description" ];
                  objects.webui = {
                    description = "Stalwart Web Interface";
                    resourceUrl = "file://${config.services.stalwart.package.webui}/webui.zip";
                    urlPrefix = [ "/admin" "/account" ];
                  };
                };
                NetworkListener = {
                  reconcile = true;
                  match = [ "name" ];
                  objects = lib.mapAttrs' (name: listener: lib.nameValuePair (id "listener" name) ({ inherit name; } // listener)) {
                    smtp = { protocol = "smtp"; bind = [ "[::]:25" ]; };
                    submissions = { protocol = "smtp"; bind = [ "[::]:465" ]; implicitTls = true; };
                    imaps = { protocol = "imap"; bind = [ "[::]:993" ]; implicitTls = true; };
                    http = { protocol = "http"; bind = [ "[::]:${toString httpPort}" ]; useTls = false; };
                  };
                };
                Certificate = {
                  reconcile = true;
                  # By its file, not by the names in the certificate.
                  match = [ "certificate" ];
                  objects.certificate = {
                    certificate = file "tls_cert";
                    privateKey = file "tls_key";
                  };
                };
                # Not reconciled: removing a domain or an account here leaves
                # it, and its mail, in Stalwart.
                Domain = {
                  match = [ "name" ];
                  objects = lib.mapAttrs'
                    (domain: _: lib.nameValuePair (id "domain" domain) {
                      name = domain;
                      catchAllAddress = catchAlls.${domain} or null;
                      certificateManagement = variant "Manual" { };
                      dkimManagement = variant "Manual" { };
                      dnsManagement = variant "Manual" { };
                    })
                    dkimKeys;
                };
                DkimSignature = {
                  reconcile = true;
                  match = [ "domainId" "selector" ];
                  objects = lib.mapAttrs'
                    (domain: secret: lib.nameValuePair (id "dkim" domain) (variant "Dkim1RsaSha256" {
                      domainId = domainId domain;
                      selector = "mail";
                      privateKey = file secret;
                    }))
                    dkimKeys;
                };
                Account = {
                  match = [ "name" "domainId" ];
                  objects = lib.mapAttrs'
                    (address: account: lib.nameValuePair (id "account" address) (variant "User" (addressFields address // {
                      aliases = map addressFields account.aliases;
                    })))
                    accounts;
                };
                Tracer = {
                  reconcile = true;
                  match = [ "@type" ];
                  objects.journal = variant "Journal" { level = "info"; };
                };
              };
            };
          };

          # What the provisioning leaves: loading the certificate, which
          # reloading the settings doesn't, the spam filter's rules, which
          # Stalwart only loads by itself when it has none, and the first
          # password of accounts without credentials, which it just created.
          # Later ones, set by the users, stay.
          systemd.services.stalwart-provision-finish = {
            description = "Stalwart's certificate, spam filter rules and first passwords";
            wantedBy = [ "multi-user.target" ];
            after = [ "stalwart-provision.service" ];
            requires = [ "stalwart-provision.service" ];
            partOf = [ "stalwart.service" ];
            path = [ pkgs.stalwart-cli pkgs.jq ];
            environment = {
              STALWART_URL = url;
              STALWART_USER = "admin";
            };
            serviceConfig = {
              Type = "oneshot";
              LoadCredential = [ "admin" ] ++ passwordHashes;
            };
            script = ''
              STALWART_PASSWORD=$(systemd-creds cat admin)
              export STALWART_PASSWORD
              stalwart-cli create Action/ReloadTlsCertificates
              stalwart-cli create Task/SpamFilterMaintenance --field maintenanceType=updateRules
              accounts=$(stalwart-cli query Account --fields id,emailAddress,credentials --json)
            '' + lib.concatStrings (lib.mapAttrsToList
              (address: account: ''
                id=$(jq -r --arg address ${address} 'select(.emailAddress == $address and (.credentials | length) == 0) | .id' <<< "$accounts")
                if [ -n "$id" ]; then
                  jq -n --rawfile hash "$CREDENTIALS_DIRECTORY/${account.passwordHash}" '{ credentials: { "0": { "@type": "Password", secret: ($hash | rtrimstr("\n")) } } }' \
                    | stalwart-cli update Account "$id" --stdin
                fi
              '')
              accounts);
          };

          services.vdirsyncer = {
            enable = true;
            jobs.calendar-feeds = {
              forceDiscover = true;
              timerConfig = {
                OnBootSec = "5min";
                OnUnitActiveSec = "1h";
              };
              # Changes to a feed's calendar get reverted to the feed, which the
              # service below downloads.
              config = {
                pairs = lib.mapAttrs
                  (name: _: {
                    a = "${name}_feed";
                    b = "${name}_calendar";
                    collections = null;
                    conflict_resolution = "a wins";
                  })
                  calendarFeeds;
                storages = lib.concatMapAttrs
                  (name: _: {
                    "${name}_feed" = {
                      type = "singlefile";
                      path = "/var/lib/vdirsyncer/calendar-feeds/${name}.ics";
                      read_only = true;
                    };
                    "${name}_calendar" = {
                      type = "caldav";
                      url = calendarUrl name;
                      username = feedsAccount;
                      "password.fetch" = [ "shell" "cat \"$CREDENTIALS_DIRECTORY/calendar_feeds\"" ];
                    };
                  })
                  calendarFeeds;
              };
            };
          };
          # Downloads the feeds, with the header the holidays API needs, creates
          # their calendars, which vdirsyncer would leave unnamed, and shares
          # them.
          systemd.services."vdirsyncer@calendar-feeds" = {
            path = [ pkgs.curl ];
            serviceConfig.LoadCredential = [ "calendar_feeds" ];
            preStart = ''
              auth="user = \"${feedsAccount}:$(cat "$CREDENTIALS_DIRECTORY/calendar_feeds")\""
            '' + lib.concatStrings (lib.mapAttrsToList
              (name: feed: ''
                curl -fsS -H 'Accept: text/calendar' -o "$STATE_DIRECTORY/${name}.ics" "${feed.url}"
                status=$(curl -sS -K - -o /dev/null -w '%{http_code}' -X MKCALENDAR -H 'Content-Type: application/xml' \
                  --data '<mkcalendar xmlns="urn:ietf:params:xml:ns:caldav"><set xmlns="DAV:"><prop><displayname>${feed.displayName}</displayname></prop></set></mkcalendar>' \
                  '${calendarUrl name}' <<< "$auth")
                # 405 if it exists.
                if [[ $status != 201 && $status != 405 ]]; then
                  echo "Creating the calendar ${name} failed with HTTP $status" >&2
                  exit 1
                fi
                curl -fsS -K - -o /dev/null -X ACL -H 'Content-Type: application/xml' \
                  --data '<acl xmlns="DAV:">${readAces}</acl>' \
                  '${calendarUrl name}' <<< "$auth"
              '')
              calendarFeeds);
          };
        };
    };

    # pasta's ports for 25, 465 and 993, see isocon's tcpPorts.
    networking.firewall.allowedTCPPorts = [ 30025 30465 30993 ];

    # The web interface, JMAP, CalDAV and CardDAV, and the ACME challenge for
    # the certificate, which the container gets.
    services.nginx = {
      enable = true;
      virtualHosts.${mailFqdn} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString httpPort}";
          proxyWebsockets = true;
          extraConfig = "client_max_body_size ${toString maxMessageSize};";
        };
      };
    };
    # The container gets the certificate as a credential, which it only reads
    # when it starts.
    security.acme.certs.${mailFqdn}.reloadServices = [ "isocon-mail.service" ];
    systemd.services.isocon-mail = {
      wants = [ "acme-${mailFqdn}.service" ];
      after = [ "acme-${mailFqdn}.service" ];
    };

    services.restic.backups.isocon-mail.timerConfig.OnCalendar = "hourly";
  };

  # host-email.nix runs on every machine: its account on the mail server.
  imports = [
    ./dashboard.nix
    ./dns.nix
    ./host-email.nix
  ];
}
