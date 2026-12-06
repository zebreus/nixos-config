# The DNS service's own records: the fleet's machines, and the zones whose
# content is maintained by hand rather than derived from the fleet.
{ lib, config, ... }:
let
  inherit (import ./helper.nix { inherit lib; }) quoteTxtEntry zoneContent;
  inherit (config.meta) ipv4Prefix ipv6Prefix;

  machines = lib.attrValues config.meta.machines;
  serversWithStaticIpv4 = lib.filter (machine: machine.staticIp4 != null) machines;
  serversWithStaticIpv6 = lib.filter (machine: machine.staticIp6 != null) machines;

  # Our network in dn42: the machines under their dn42 names at their mesh
  # addresses, served by our nameservers under their dn42 names, also at their
  # mesh addresses.
  dn42Nameservers = map
    (name:
      let machine = config.meta.machines.${name}; in {
        name = "${machine.dns.name}.antibuilding.dn42";
        ip4 = machine.antibuildingIp4;
        ip6 = machine.antibuildingIp6;
        inherit (machine.dns) primary;
      })
    (builtins.attrNames config.meta.services.dns.hosts);

  # The reverse zones of the mesh's ranges: the /48 of ipv6Prefix, where a
  # machine's address ends in ::<address>, and the /27 from .128 on in
  # ipv4Prefix (RFC 2317).
  reverseNibbles = hex: lib.concatStringsSep "." (lib.reverseList (lib.stringToCharacters hex));
  reverse6 = reverseNibbles (lib.concatMapStrings (lib.fixedWidthString 4 "0") (lib.take 3 (lib.splitString ":" ipv6Prefix ++ [ "0" "0" ])));
  reverseLabel = machine: reverseNibbles (lib.fixedWidthString 20 "0" (toString machine.address));
  reverse4 = "128/27.${lib.concatStringsSep "." (lib.reverseList (lib.splitString "." ipv4Prefix))}";

  dn42Zones = {
    "antibuilding.dn42" = lib.concatMapStrings
      (machine: ''
        ${machine.name} IN AAAA ${machine.antibuildingIp6}
        ${machine.name} IN A ${machine.antibuildingIp4}
      '')
      machines;
    "zebreus.dn42" = "";
    "${reverse6}.ip6.arpa" = lib.concatMapStrings
      (machine: ''
        ${reverseLabel machine} PTR ${machine.name}.antibuilding.dn42.
      '')
      machines;
    "${reverse4}.in-addr.arpa" = lib.concatMapStrings
      (machine: ''
        ${toString (machine.address + 128)} PTR ${machine.name}.antibuilding.dn42.
      '')
      machines;
  };

  # Every dn42 zone gets the prologue of a zone we are authoritative for, with
  # the nameservers under their dn42 names.
  dn42ZoneContent = lib.mapAttrs
    (zone: records: lib.mkMerge [ (zoneContent zone dn42Nameservers) records ])
    dn42Zones;
in
{
  config.modules.dns.zones = lib.mkMerge [
    {
      ${config.modules.dns.mainDomain} = lib.mkMerge
        ([
          ''
            ; Records for globally reachable static ips
          ''
        ] ++
        (builtins.map
          (machine: ''
            ; Public ipv4 entry for ${machine.name}
            ${machine.name}.outside IN A ${builtins.toString machine.staticIp4}
          '')
          serversWithStaticIpv4)
        ++
        (builtins.map
          (machine: ''
            ; Public ipv6 entry for ${machine.name}
            ${machine.name}.outside IN AAAA ${builtins.toString machine.staticIp6}
          '')
          serversWithStaticIpv6)
        ++
        (builtins.map
          (machine: ''
            ; Internal for ${machine.name}
            ${machine.name} IN AAAA ${machine.antibuildingIp6}
            ${machine.name} IN A ${machine.antibuildingIp4}
          '')
          machines)
        );
    }

    {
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
    }

    # The dn42 zones are ours like the public ones; only their nameservers
    # live in dn42.
    (lib.optionalAttrs (config.meta.services.dn42.host != null) dn42ZoneContent)
  ];
}
