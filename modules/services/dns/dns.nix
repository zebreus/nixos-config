# The zones we are authoritative for: the records every public and every dn42
# zone shares, the fleet's own records, and the zones maintained by hand.
{ lib, config, ... }:
let
  inherit (import ../../helpers/dns.nix { inherit lib; }) quoteTxtEntry;
  inherit (config.meta) ipv4Prefix ipv6Prefix infraDomain infraDomainDn42;

  # Our nameservers, by their public names and addresses, or in dn42 by their
  # dn42 names and mesh addresses.
  nameservers = dn42: map
    (name:
      let machine = config.meta.machines.${name}; in
      if dn42 then {
        name = "${machine.dns.name}.${infraDomainDn42}";
        ip4 = machine.antibuildingIp4;
        ip6 = machine.antibuildingIp6;
        inherit (machine.dns) primary;
      } else {
        name = "${machine.dns.name}.${infraDomain}";
        ip4 = machine.staticIp4;
        ip6 = machine.staticIp6;
        inherit (machine.dns) primary;
      })
    (builtins.attrNames config.meta.services.dns.hosts);

  # The records every zone we are authoritative for shares: the prologue, the
  # nameservers, and their names inside the zone. The zones we serve in dn42
  # get its nameservers: the dn42 names, and the reverse zones of the mesh's
  # prefixes (fd10:2030 and 172.20.179).
  zoneContent = zone:
    let
      ns = nameservers (
        lib.hasSuffix ".dn42" zone
        || lib.hasSuffix "${reverse6Prefix}.ip6.arpa" zone
        || lib.hasSuffix "${reverse4Prefix}.in-addr.arpa" zone
      );
    in
    lib.mkMerge ([
      (lib.mkBefore ''
        $TTL 60
        $ORIGIN ${zone}.
        @ SOA ${(lib.findSingle (nameserver: nameserver.primary) null null ns).name}. lennart.zebre.us. 0 14400 3600 604800 300
      '')
      ''
        ; TXT for keyoxide
        @ IN TXT ${quoteTxtEntry "openpgp4fpr:2D53CFEA1AB4017BB327AFE310A46CC3152D49C5"}
      ''
    ]
    ++
    (lib.map (nameserver: "@ NS ${nameserver.name}.") ns)
    ++
    (lib.concatMap
      (nameserver:
        (lib.optional (nameserver.ip4 != null) "${lib.removeSuffix ".${zone}" nameserver.name} A ${nameserver.ip4}")
          ++
          (lib.optional (nameserver.ip6 != null) "${lib.removeSuffix ".${zone}" nameserver.name} AAAA ${nameserver.ip6}"))
      (lib.filter (nameserver: lib.hasSuffix ".${zone}" nameserver.name) ns)));

  # The zones we are authoritative for.
  managedZones = [
    infraDomain
    # Used for my external stuff. Matrix, mail, etc.
    "zebre.us"
    # I use this domains for hosting random stuff with github pages
    "wirs.ing"
    # Hosts a badly drawn picture of a unicorn
    "einhorn.jetzt"
    # Hosts a simplified version of the TU Darmstadt Mensa menu
    "essen.jetzt"
    # Hosts rudelblinken stuff
    "rudelb.link"
    # Redirects to chaos-darmstadt.de
    "chaosdarmstadt.de"
    # Tracks the state of FPGA tooling in rust, hosted on github pages
    "arewefpgayet.rs"
    # Maybe I will use this for an url shortener or something. nothing for now
    "zeb.rs"
    # Used for a shitty event that wont happen anyway
    "darmfest.de"
    # Used for a personal blog
    "dumb.place"
    # N50 camp event server (containerized event services)
    "n50.camp"
    # N50 camp under the n50.lat org domain, and its year as a zone of its own
    # delegated from it (see services/event-n50camp)
    "camp.n50.lat"
    "2026.camp.n50.lat"
    # Static gulasch.site web properties (see services/gulasch-sites/dns.nix)
    "gulasch.site"
    # Parody of suckless.org (see services/suckmore-org/dns.nix)
    "suckmore.org"
    # Externally managed, on a VPS outside the fleet
    "slopfarm.de"
    # ENUM for the Berlin landline +49 30 2000 7643
    "3.4.6.7.0.0.0.2.0.3.9.4.e164.arpa"
    # The mesh in dn42: its names and the reverse zones of its ranges
    infraDomainDn42
    "zebreus.dn42"
    "${reverse6}.ip6.arpa"
    "${reverse4}.in-addr.arpa"
  ];

  machines = lib.attrValues config.meta.machines;

  # The public addresses of the machines that have them.
  outsideRecords = lib.concatMapStrings
    (machine:
      lib.optionalString (machine.staticIp4 != null) "${machine.name}.outside IN A ${machine.staticIp4}\n"
      + lib.optionalString (machine.staticIp6 != null) "${machine.name}.outside IN AAAA ${machine.staticIp6}\n"
    )
    machines;

  # Every machine under its own name, at its mesh addresses. Valid in any zone
  # whose origin these names belong to, public or dn42.
  insideRecords = lib.concatMapStrings
    (machine: ''
      ${machine.name} IN AAAA ${machine.antibuildingIp6}
      ${machine.name} IN A ${machine.antibuildingIp4}
    '')
    machines;

  # The reverse zones of the mesh's ranges: the /48 of ipv6Prefix, where a
  # machine's address ends in ::<address>, and the /27 from .128 on in
  # ipv4Prefix (RFC 2317). The prefixes themselves name the parent zones.
  reverseNibbles = hex: lib.concatStringsSep "." (lib.reverseList (lib.stringToCharacters hex));
  reverse6Prefix = reverseNibbles (lib.concatMapStrings (lib.fixedWidthString 4 "0") (lib.splitString ":" ipv6Prefix));
  reverse4Prefix = lib.concatStringsSep "." (lib.reverseList (lib.splitString "." ipv4Prefix));
  reverse6 = reverseNibbles (lib.concatMapStrings (lib.fixedWidthString 4 "0") (lib.take 3 (lib.splitString ":" ipv6Prefix ++ [ "0" "0" ])));
  reverseLabel = machine: reverseNibbles (lib.fixedWidthString 20 "0" (toString machine.address));
  reverse4 = "128/27.${reverse4Prefix}";
in
{
  config.modules.dns.zones = lib.mkMerge [
    # Every zone gets the records all our zones share.
    (lib.genAttrs managedZones (zone: zoneContent zone))

    # The records of those zones, by zone.
    {
      ${infraDomain} = lib.mkMerge [
        ''
          ; Public and internal entry for each machine
        ''
        outsideRecords
        insideRecords
      ];
      ${infraDomainDn42} = lib.mkMerge [
        ''
          ; Every machine, at its mesh addresses
        ''
        insideRecords
      ];

      "${reverse6}.ip6.arpa" = lib.concatMapStrings
        (machine: ''
          ${reverseLabel machine} PTR ${machine.name}.${infraDomainDn42}.
        '')
        machines;
      "${reverse4}.in-addr.arpa" = lib.concatMapStrings
        (machine: ''
          ${toString (machine.address + 128)} PTR ${machine.name}.${infraDomainDn42}.
        '')
        machines;

      # I use this domains for hosting random stuff with github pages
      "wirs.ing" = ''
        ; various github pages
        ofborg IN CNAME zebreus.github.io.
        search IN CNAME zebreus.github.io.
        coreboot IN CNAME zebreus.github.io.
        custom IN CNAME zebreus.github.io.
        _github-pages-challenge-zebreus IN TXT ${quoteTxtEntry "3a57be146a6065e7abbae1a5783afa"}
      '';

      # Tracks the state of FPGA tooling in rust
      "arewefpgayet.rs" = ''
        ; github pages
        _github-pages-challenge-zebreus IN TXT ${quoteTxtEntry "f7d8d52104e96bad66360f3cbeee68"}
        @	IN A 185.199.108.153
        @	IN A 185.199.109.153
        @	IN A 185.199.110.153
        @	IN A 185.199.111.153
        @	IN AAAA 2606:50c0:8000::153
        @	IN AAAA 2606:50c0:8001::153
        @	IN AAAA 2606:50c0:8002::153
        @	IN AAAA 2606:50c0:8003::153
        www IN CNAME zebreus.github.io.

        ; google site verification
        @ IN TXT ${quoteTxtEntry "google-site-verification=-pavC7RmidA9vwBmeAh0X6ZYT10EOPWFJ_3TC9pXs_c"}
      '';

      # Hosts a badly drawn picture of a unicorn
      "einhorn.jetzt" = ''
        ; github pages
        _github-pages-challenge-zebreus IN TXT ${quoteTxtEntry "039c1f2cef900279d730d61bbf2295"}
        @	IN A 185.199.108.153
        @	IN A 185.199.109.153
        @	IN A 185.199.110.153
        @	IN A 185.199.111.153
        @	IN AAAA 2606:50c0:8000::153
        @	IN AAAA 2606:50c0:8001::153
        @	IN AAAA 2606:50c0:8002::153
        @	IN AAAA 2606:50c0:8003::153
        www IN CNAME zebreus.github.io.

        ; google site verification
        @ IN TXT ${quoteTxtEntry "google-site-verification=N11GiQq5grX82UY2Ik0dn4AQ7NpFd4dl_Sg2G2BYrvU"}
      '';

      # Externally managed, on a VPS outside the fleet
      "slopfarm.de" = ''
        ; The VPS, and everything below it
        @ IN A 45.13.237.176
        @ IN AAAA 2a0e:97c0:711:11b::1
        * IN A 45.13.237.176
        * IN AAAA 2a0e:97c0:711:11b::1
      '';
    }
  ];
}
