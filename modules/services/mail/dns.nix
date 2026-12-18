{ lib, config, ... }:
let
  publicKeys = import ../../../secrets/public-keys.nix;
  inherit (import ../../helpers/dns.nix { inherit lib; }) quoteTxtEntry;


  machinesThatCanReceiveMail = config.meta.managedMachines;

  # The mail server is named directly by the service; atMostOne ⇒ may be null.
  mailHost = config.meta.services.mail.host;
  mailServer = config.meta.machines.${mailHost};
in
{
  config.modules.dns.zones = {
    # Used for infrastructure and internal names
    ${config.meta.infraDomain} = ''
      ; Records for mail
      @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:dmarc-reports@zebre.us; ruf=mailto:dmarc-reports@zebre.us"}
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
    ''
    +
    (builtins.concatStringsSep "\n" (
      builtins.map
        # TODO: Verify that autodiscovery works like this
        (machine: ''
          ; Mail records for ${machine.name}
          _dmarc.${machine.name} TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:dmarc-reports@zebre.us; ruf=mailto:dmarc-reports@zebre.us"}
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
        ; The key lego made, until the certificate with the fixed one is out.
        _25._tcp.mail IN TLSA 3 1 1 2eaf523260d04407e32ddf16e75b70d5f3d4a40f199a7262c11af4b9c4c7ea98

      '') + ''
        ; Records for mail
        @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
        mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
        _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:dmarc-reports@zebre.us; ruf=mailto:dmarc-reports@zebre.us"}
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
      '';

    # An event domain
    "darmfest.de" = ''
      ; Records for mail
      @ IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      mail IN TXT ${quoteTxtEntry "v=spf1 a:mail.zebre.us -all"}
      _dmarc IN TXT ${quoteTxtEntry "v=DMARC1; p=reject; fo=1; adkim=s; aspf=s; ri=86400; rua=mailto:dmarc-reports@zebre.us; ruf=mailto:dmarc-reports@zebre.us"}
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
    '';
  };
}
