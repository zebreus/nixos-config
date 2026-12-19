{ lib, config, ... }:
let
  publicKeys = import ../../../secrets/public-keys.nix;
  inherit (import ../../helpers/dns.nix { inherit lib; }) quoteTxtEntry;


  machinesThatCanReceiveMail = config.meta.managedMachines;

  # The mail server is named directly by the service; atMostOne ⇒ may be null.
  mailHost = config.meta.services.mail.host;
  mailServer = config.meta.machines.${mailHost};

  # MTA-STS, whose policy ./default.nix serves (the id changes with it), and
  # where senders report TLS problems with it or DANE. Stalwart reads the
  # reports to postmaster@.
  tlsRecords = ''
    _mta-sts IN TXT ${quoteTxtEntry "v=STSv1; id=20261218"}
    mta-sts IN CNAME mail.zebre.us.
    _smtp._tls IN TXT ${quoteTxtEntry "v=TLSRPTv1; rua=mailto:postmaster@zebre.us"}
  '';

  # All _dmarc records send their reports to postmaster@zebre.us, where
  # Stalwart reads them. For the domains besides zebre.us, senders only do
  # that when zebre.us allows it with these records (RFC 7489 7.1).
  reportAuthorizations = lib.concatMapStrings
    (domain: "${domain}._report._dmarc IN TXT ${quoteTxtEntry "v=DMARC1"}\n")
    ([ config.meta.infraDomain "darmfest.de" ]
      ++ map (machine: "${machine.name}.${config.meta.infraDomain}") machinesThatCanReceiveMail);
in
{
  config.modules.dns.zones = {
    # Used for infrastructure and internal names
    ${config.meta.infraDomain} = ''
      ; Records for mail
      @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:postmaster@zebre.us; ruf=mailto:postmaster@zebre.us"}
      mail._domainkey IN TXT ${quoteTxtEntry "v=DKIM1; k=rsa; s=email; p=${publicKeys.antibuild_ing_dkim}"}
      @ IN MX 30 mail.zebre.us.
      ; Autodiscovery. Only implicit TLS, nothing on 587 and 143:
      _submission._tcp IN SRV 0 0 0 .
      _submissions._tcp IN SRV 0 5 465 mail.zebre.us.
      _imap._tcp IN SRV 0 0 0 .
      _imaps._tcp IN SRV 0 5 993 mail.zebre.us.
      ; CalDAV, CardDAV and JMAP, only over HTTPS:
      _caldav._tcp IN SRV 0 0 0 .
      _caldavs._tcp IN SRV 0 5 443 mail.zebre.us.
      _carddav._tcp IN SRV 0 0 0 .
      _carddavs._tcp IN SRV 0 5 443 mail.zebre.us.
      _jmap._tcp IN SRV 0 5 443 mail.zebre.us.
      ${tlsRecords}
    ''
    +
    (builtins.concatStringsSep "\n" (
      builtins.map
        # TODO: Verify that autodiscovery works like this
        (machine: ''
          ; Mail records for ${machine.name}
          _dmarc.${machine.name} TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:postmaster@zebre.us; ruf=mailto:postmaster@zebre.us"}
          ${machine.name} TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
          mail._domainkey.${machine.name} TXT ${quoteTxtEntry "v=DKIM1; k=rsa; s=email; p=${publicKeys."${machine.name}_dkim"}"}
          ${machine.name} MX 30 mail.zebre.us.
          ; Autodiscovery. Only implicit TLS, nothing on 587 and 143:
          _submission._tcp.${machine.name} SRV 0 0 0 .
          _submissions._tcp.${machine.name} SRV 0 5 465 mail.zebre.us.
          _imap._tcp.${machine.name} SRV 0 0 0 .
          _imaps._tcp.${machine.name} SRV 0 5 993 mail.zebre.us.
        '')
        machinesThatCanReceiveMail));

    # Used for my external stuff. Matrix, mail, etc.
    "zebre.us" =
      (lib.optionalString (mailHost != null) ''
        ; Main mail entry
        mail IN A ${mailServer.staticIp4}
        mail IN AAAA ${mailServer.staticIp6}
        ; DANE: senders that check it only take the fixed key of the
        ; certificate, see security.acme in ./default.nix.
        _25._tcp.mail IN TLSA 3 1 1 ${publicKeys.mail_zebre_us_tls_spki_sha256}

      '') + ''
        ; Records for mail
        @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
        mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
        _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:postmaster@zebre.us; ruf=mailto:postmaster@zebre.us"}
        ${reportAuthorizations}
        mail._domainkey IN TXT ${quoteTxtEntry "v=DKIM1; k=rsa; s=email; p=${publicKeys.zebre_us_dkim}"}
        @ IN MX 30 mail.zebre.us.
        ; Autodiscovery. Only implicit TLS, nothing on 587 and 143:
        _submission._tcp IN SRV 0 0 0 .
        _submissions._tcp IN SRV 0 5 465 mail.zebre.us.
        _imap._tcp IN SRV 0 0 0 .
        _imaps._tcp IN SRV 0 5 993 mail.zebre.us.
        ; CalDAV, CardDAV and JMAP, only over HTTPS:
        _caldav._tcp IN SRV 0 0 0 .
        _caldavs._tcp IN SRV 0 5 443 mail.zebre.us.
        _carddav._tcp IN SRV 0 0 0 .
        _carddavs._tcp IN SRV 0 5 443 mail.zebre.us.
        _jmap._tcp IN SRV 0 5 443 mail.zebre.us.
        ${tlsRecords}
      '';

    # An event domain
    "darmfest.de" = ''
      ; Records for mail
      @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:postmaster@zebre.us; ruf=mailto:postmaster@zebre.us"}
      mail._domainkey IN TXT ${quoteTxtEntry "v=DKIM1; k=rsa; s=email; p=${publicKeys.darmfest_de_dkim}"}
      @ IN MX 30 mail.zebre.us.
      ; Autodiscovery. Only implicit TLS, nothing on 587 and 143:
      _submission._tcp IN SRV 0 0 0 .
      _submissions._tcp IN SRV 0 5 465 mail.zebre.us.
      _imap._tcp IN SRV 0 0 0 .
      _imaps._tcp IN SRV 0 5 993 mail.zebre.us.
      ; CalDAV, CardDAV and JMAP, only over HTTPS:
      _caldav._tcp IN SRV 0 0 0 .
      _caldavs._tcp IN SRV 0 5 443 mail.zebre.us.
      _carddav._tcp IN SRV 0 0 0 .
      _carddavs._tcp IN SRV 0 5 443 mail.zebre.us.
      _jmap._tcp IN SRV 0 5 443 mail.zebre.us.
      ${tlsRecords}
    '';
  };
}
