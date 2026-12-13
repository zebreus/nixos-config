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
  # TODO: 25, 465 and 993 once Stalwart replaces the old mail server.
  ports = { smtp = 2525; submissions = 4465; imaps = 9993; };

  # Stalwart in a gVisor sandbox.
  stalwart = {
    tcpPorts = map (port: { inherit port; mode = "global"; ipv6 = true; }) (lib.attrValues ports)
      ++ [{ port = httpPort; }];
    # SMTP to other servers, HTTPS for the spam filter's rules, DNS for kresd,
    # also to this host's own nameserver, Pyzor, and the monitoring's OTLP
    # receiver.
    outgoingTcpPorts = [
      { port = 25; }
      { port = 443; }
      { port = 53; local = true; }
      { port = 4318; local = true; internal = true; global = false; }
    ];
    outgoingUdpPorts = [{ port = 53; local = true; } { port = 24441; }];
    persist = [{ path = "/var/lib/stalwart"; }];
    credentials = {
      admin = config.age.secrets.stalwart_admin_password.path;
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
      in
      {
        services.stalwart = {
          enable = true;
          package = pkgs.stalwart_1;
          stateVersion = "26.11";
          url = "https://${mailFqdn}";
          # For the provisioning, with the password from the credential of the
          # same name.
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
                  accounts;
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
            };
            objects = {
              NetworkListener = {
                reconcile = true;
                match = [ "name" ];
                objects = lib.mapAttrs' (name: listener: lib.nameValuePair (id "listener" name) ({ inherit name; } // listener)) {
                  smtp = { protocol = "smtp"; bind = [ "[::]:${toString ports.smtp}" ]; };
                  submissions = { protocol = "smtp"; bind = [ "[::]:${toString ports.submissions}" ]; implicitTls = true; };
                  imaps = { protocol = "imap"; bind = [ "[::]:${toString ports.imaps}" ]; implicitTls = true; };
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
              # Not reconciled: removing a domain or an account here leaves it,
              # and its mail, in Stalwart.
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

        # Accounts without credentials, which the provisioning just created,
        # get their first password. Later ones, set by the users, stay.
        systemd.services.stalwart-passwords = {
          description = "Stalwart's first passwords";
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

        # Spamhaus and URIBL refuse queries that come through public resolvers.
        services.kresd.enable = true;
        networking.nameservers = [ "127.0.0.1" ];
      };
  };
in
{
  config = lib.mkIf cfg.enable {
    age.secrets = lib.genAttrs ([ "stalwart_admin_password" ] ++ lib.attrValues dkimKeys ++ passwordHashes) (_: { });

    # TODO: replaces isocon.mail once it's tested.
    isocon.mail-next = stalwart;

    # simple-nixos-mailserver in a gVisor sandbox.
    isocon.mail = {
      # 9154 is the postfix exporter's.
      tcpPorts = map (port: { inherit port; mode = "global"; ipv6 = true; }) [ 25 465 993 9154 ];
      # SMTP to other servers, DNS for kresd, also to this host's own
      # nameserver, and rspamd's maps and fuzzy hashes.
      outgoingTcpPorts = [{ port = 25; } { port = 80; } { port = 443; } { port = 53; local = true; }];
      outgoingUdpPorts = [{ port = 11335; } { port = 53; local = true; }];
      persist = [
        { path = "/var/vmail"; backup = true; }
        { path = "/var/lib/dovecot"; }
        { path = "/var/lib/postfix"; }
        { path = "/var/lib/rspamd"; }
        { path = "/var/lib/redis-rspamd"; }
      ];
      # Maildirs change by renames, so they can be backed up while running.
      duringBackup = "run";
      credentials = {
        tls_cert = "${certDirectory}/fullchain.pem";
        tls_key = "${certDirectory}/key.pem";
      } // lib.genAttrs (lib.attrValues dkimKeys ++ passwordHashes) (secret: config.age.secrets.${secret}.path);
      config = { config, pkgs, ... }: {
        mailserver = {
          enable = true;
          stateVersion = 3;
          fqdn = mailFqdn;
          domains = lib.attrNames dkimKeys;
          dkim.domains = lib.mapAttrs (_: secret: { selectors.mail.keyFile = "/run/credentials/rspamd.service/${secret}"; }) dkimKeys;

          messageSizeLimit = maxMessageSize;

          # Spamhaus and URIBL refuse queries that come through public resolvers.
          localDnsResolver = true;

          accounts = lib.mapAttrs
            (_: account: {
              aliases = account.aliases ++ map (domain: "@${domain}") account.catchAll;
              hashedPasswordFile = "/run/credentials/dovecot.service/${account.passwordHash}";
            })
            accounts;

          # Default directory for mail storage
          storage.path = "/var/vmail";
          # Mail indices do not need to be backed up
          indexDir = "/var/lib/dovecot/indices";
          fullTextSearch = {
            enable = true;
            # index new email as they arrive
            autoIndex = true;
            # Indexing memory limit in MiB
            memoryLimit = 400;
          };

          # dovecot's copy; postfix reads its own, below.
          x509 = {
            certificateFile = "/run/credentials/dovecot.service/tls_cert";
            privateKeyFile = "/run/credentials/dovecot.service/tls_key";
          };
        };

        # kresd, from localDnsResolver.
        networking.nameservers = [ "127.0.0.1" ];

        systemd.services = {
          dovecot.serviceConfig.LoadCredential = [ "tls_cert" "tls_key" ] ++ passwordHashes;
          postfix.serviceConfig.LoadCredential = [ "tls_cert" "tls_key" ];
          rspamd.serviceConfig.LoadCredential = lib.attrValues dkimKeys;
          # postmap drops root for the owner of its input, a store file, which
          # the guest sees as nobody, and then can't write the map. -o keeps
          # root, as postalias already does. In ExecStart, as script would
          # refer to itself.
          postfix-setup.serviceConfig.ExecStart = lib.mkForce (pkgs.writeShellScript "postfix-setup"
            ("set -e\n" + builtins.replaceStrings [ "/bin/postmap " ] [ "/bin/postmap -o " ] config.systemd.services.postfix-setup.script));
        };

        services.postfix.settings.main = {
          smtpd_tls_chain_files = lib.mkForce [ "/run/credentials/postfix.service/tls_key" "/run/credentials/postfix.service/tls_cert" ];
          # Not the guest's other addresses. The host and its other containers
          # connect from pasta's addresses or the host's public ones, and have
          # to log in like everyone else.
          mynetworks = [ "127.0.0.0/8" "[::1]/128" ];

          smtp_host_lookup = [ "native" "dns" ];

          # Some customized error messages
          bounce_template_file = "${./bounce.cf}";
        };

        services.rspamd.extraConfig = ''
          actions {
            reject = null; # Disable rejects, default is 15
            add_header = 13; # Add header when reaching this score
            greylist = 10; # Apply greylisting when reaching this score
          }
        '';

        services.prometheus.exporters.postfix = {
          enable = true;
          listenAddress = "[::]";
        };
      };
    };

    # pasta's ports for 25, 465 and 993, see isocon's tcpPorts, and Stalwart's
    # test ports.
    networking.firewall.allowedTCPPorts = [ 30025 30465 30993 ] ++ lib.attrValues ports;
    monitoring.scrapePorts = [ 9154 ];

    # The web interface, JMAP, CalDAV and CardDAV, and the ACME challenge for
    # the certificate, which the mail container gets.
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
    # The containers get the certificate as a credential, which they only read
    # when they start.
    security.acme.certs.${mailFqdn}.reloadServices = [ "isocon-mail.service" "isocon-mail-next.service" ];
    systemd.services = lib.genAttrs [ "isocon-mail" "isocon-mail-next" ] (_: {
      wants = [ "acme-${mailFqdn}.service" ];
      after = [ "acme-${mailFqdn}.service" ];
    });

    services.restic.backups.isocon-mail.timerConfig.OnCalendar = "hourly";
  };

  # host-email.nix runs on every machine: its account on the mail server.
  imports = [
    ./dns.nix
    ./host-email.nix
  ];
}
