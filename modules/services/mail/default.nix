{ lib, config, pkgs, ... }:
let
  cfg = config.meta.self.mail;
  inherit (cfg) baseDomain;
  mailFqdn = "mail.${baseDomain}";
  certDirectory = config.security.acme.certs.${mailFqdn}.directory;
  # The certificate's key is fixed instead of new at every renewal, because
  # the TLSA record in ./dns.nix pins it. ${mailFqdn}.csr is made with it.
  tlsKey = "${builtins.replaceStrings [ "." ] [ "_" ] mailFqdn}_tls_key";
  monitoring = config.meta.machines.${config.meta.services.monitoring.host};

  # The mail domains besides the machines' ones, which also have MTA-STS.
  domains = [ baseDomain config.meta.infraDomain "darmfest.de" ];
  # All mail domains, each with the secret of its DKIM key.
  dkimKeys = lib.genAttrs domains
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
    # Fills the calendars of ./calendar-feeds.nix.
    "feeds@${baseDomain}" = {
      passwordHash = "feeds_mail_passwordhash";
      aliases = [ ];
      catchAll = [ ];
    };
    # Sends Vaultwarden's mails (../vaultwarden).
    "warden@${baseDomain}" = {
      passwordHash = "warden_mail_passwordhash";
      aliases = [ ];
      catchAll = [ ];
    };
    # Sends Monica's reminders (../monica).
    "monica@${baseDomain}" = {
      passwordHash = "monica_mail_passwordhash";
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

  maxMessageSize = (2048 + 50) * 1024 * 1024; # 2 GiB + 50 MiB
  # JMAP, CalDAV, CardDAV and the web interface, behind nginx.
  httpPort = 8080;
in
{
  config = lib.mkIf cfg.enable {
    age.secrets = lib.genAttrs ([ "stalwart_admin_password" "gmail_send_credentials" ] ++ lib.attrValues dkimKeys ++ passwordHashes) (_: { }) // {
      # The ACME service copies it next to the certificate.
      ${tlsKey}.owner = "acme";
    };

    # Stalwart in a gVisor sandbox.
    isocon.mail = {
      tcpPorts = map (port: { inherit port; mode = "global"; ipv6 = true; }) [ 25 465 993 ]
        ++ [{ port = httpPort; }];
      # SMTP to other servers, HTTPS for the spam filter's rules, Pyzor, and the
      # monitoring's OTLP receiver.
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
        tls_cert = "${certDirectory}/fullchain.pem";
        tls_key = "${certDirectory}/key.pem";
        gmail_send_credentials = config.age.secrets.gmail_send_credentials.path;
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
        in
        {
          imports = [ ./gmail-send/module.nix ];

          # My Gmail address, for which the server may only send.
          services.gmail-send = {
            enable = true;
            account = "lennart@${baseDomain}";
            address = "lennarteichhorn@gmail.com";
            credentials = "gmail_send_credentials";
            metrics = "http://[${monitoring.antibuildingIp6}]:4318/v1/metrics";
          };

          services.stalwart = {
            enable = true;
            # Patched, see ./stalwart.nix.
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
                # A connection may carry the biggest message, also over a slow
                # link, instead of 250 MB in 10 minutes.
                MtaInboundSession = {
                  transferLimit."else" = toString maxMessageSize;
                  maxDuration."else" = "1h";
                };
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
                # Bans end after a day instead of never: spammers can push a
                # big provider's shared mail server over the abuse limit, and
                # a client retrying an old password can lock out its network.
                Security = lib.genAttrs [ "abuseBanPeriod" "authBanPeriod" "loiterBanPeriod" "scanBanPeriod" ] (_: 24 * 60 * 60 * 1000);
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
                # Only the limit per IP. Stalwart's default limit of 25 mails an
                # hour from a sender domain to a recipient deferred bursts, like
                # greylisting; spam goes to Junk instead.
                MtaInboundThrottle = {
                  reconcile = true;
                  match = [ "description" ];
                  objects.ip = {
                    description = "Sender IP throttle";
                    key = [ "remoteIp" ];
                    rate = { count = 5; period = 1000; };
                  };
                };
                # Mail that Gmail forwards counts as sent to the Gmail address
                # in its To or Cc, and not to the account, where Gmail sends
                # it: this takes back FORGED_RECIPIENTS. The rest of the spam
                # filter checks it like other mail, after Gmail kept its spam.
                SpamRule = {
                  match = [ "name" ];
                  objects.gmail-forward = variant "Any" {
                    name = "GMAIL_FORWARD";
                    condition = {
                      match = [{
                        "if" =
                          let address = config.services.gmail-send.address; in
                          "env_from.domain == 'gmail.com' && starts_with(env_from.local, '${lib.head (lib.splitString "@" address)}+caf_=') && $SPF_ALLOW && $FORGED_RECIPIENTS && (contains_ignore_case(to, '${address}') || contains_ignore_case(cc, '${address}'))";
                        "then" = "'GMAIL_FORWARD'";
                      }];
                      "else" = "false";
                    };
                  };
                };
                SpamTag = {
                  match = [ "tag" ];
                  objects.gmail-forward-score = variant "Score" { tag = "GMAIL_FORWARD"; score = -2.0; };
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
          # Stalwart only loads by itself when it has none, the first password
          # of accounts without credentials, which it just created (later
          # ones, set by the users, stay), and the Gmail address as a JMAP
          # identity of its account, as Stalwart only makes them for the
          # accounts' own addresses.
          systemd.services.stalwart-provision-finish = {
            description = "Stalwart's certificate, spam filter rules, first passwords and Gmail identity";
            wantedBy = [ "multi-user.target" ];
            after = [ "stalwart-provision.service" ];
            requires = [ "stalwart-provision.service" ];
            partOf = [ "stalwart.service" ];
            path = [ pkgs.stalwart-cli pkgs.jq pkgs.curl ];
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
              accounts) + (
              let gmail = config.services.gmail-send; in ''
                # As the account, which the admin may act as.
                jmap() {
                  curl --fail --silent --show-error --variable %STALWART_PASSWORD \
                    --expand-user ${lib.escapeShellArg "${gmail.account}%admin:{{STALWART_PASSWORD}}"} "$@"
                }
                id=$(jmap ${url}/jmap/session | jq -r '.primaryAccounts["urn:ietf:params:jmap:submission"]')
                call() {
                  jq -c --arg id "$id" '{ using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:submission"], methodCalls: [[.[0], .[1] + { accountId: $id }, "0"]] }' \
                    | jmap --json @- ${url}/jmap/ | jq '.methodResponses[0][1]'
                }
                identities=$(echo '["Identity/get", {}]' | call)
                if ! jq -e --arg email ${gmail.address} '.list | any(.email == $email)' <<< "$identities" > /dev/null; then
                  # Named like the account's own identity.
                  jq --arg email ${gmail.address} --arg account ${gmail.account} '["Identity/set", { create: { gmail: { email: $email, name: (.list | map(select(.email == $account)) | first | .name // "") } } }]' <<< "$identities" \
                    | call | jq -e '.created.gmail // error("Stalwart refused the identity: \(.notCreated)")'
                fi
              ''
            ) + ''
              # Monica's sync (../monica/sync.nix) edits my contacts and my
              # calendar.
              for collection in card cal; do
                curl --fail --silent --show-error --variable %STALWART_PASSWORD \
                  --expand-user ${lib.escapeShellArg "lennart@${baseDomain}%admin:{{STALWART_PASSWORD}}"} \
                  -X ACL -H 'Content-Type: application/xml' \
                  --data '<acl xmlns="DAV:"><ace><principal><href>/dav/pal/${lib.escapeURL "monica@${baseDomain}"}/</href></principal><grant><privilege><read/></privilege><privilege><write/></privilege></grant></ace></acl>' \
                  "${url}/dav/$collection/${lib.escapeURL "lennart@${baseDomain}"}/default/"
              done
            '';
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
        # gmail-send's home page and privacy policy, which Google wants before
        # it lets it send for longer than a week.
        locations."/gmail-send/".alias = "${./gmail-send/site}/";
      };
      # The MTA-STS policy of all the domains. When it changes, so does the id
      # in their _mta-sts records in ./dns.nix. In testing mode, senders only
      # report TLS problems.
      virtualHosts."mta-sts.${baseDomain}" = {
        serverAliases = map (domain: "mta-sts.${domain}") (lib.remove baseDomain domains);
        enableACME = true;
        forceSSL = true;
        locations."= /.well-known/mta-sts.txt".alias = pkgs.writeText "mta-sts.txt" ''
          version: STSv1
          mode: testing
          mx: ${mailFqdn}
          max_age: 86400
        '';
      };
    };
    security.acme.certs.${mailFqdn} = {
      # Only gets the request signed, so the key stays.
      csr = "${./. + "/${mailFqdn}.csr"}";
      csrKey = config.age.secrets.${tlsKey}.path;
      # The container gets the certificate as a credential, which it only
      # reads when it starts.
      reloadServices = [ "isocon-mail.service" ];
    };
    systemd.services.isocon-mail = {
      wants = [ "acme-${mailFqdn}.service" ];
      after = [ "acme-${mailFqdn}.service" ];
    };

    services.restic.backups.isocon-mail.timerConfig.OnCalendar = "hourly";
  };

  # host-email.nix runs on every machine: its account on the mail server.
  imports = [
    ./calendar-feeds.nix
    ./dashboard.nix
    ./dns.nix
    ./host-email.nix
    ./stalwart.nix
  ];
}
