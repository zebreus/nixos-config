# The DNS service's own records: the fleet's machines, and the zones whose
# content is maintained by hand rather than derived from the fleet.
{ lib, config, ... }:
let
  inherit (import ./helper.nix { inherit lib; }) quoteTxtEntry;

  machines = lib.attrValues config.meta.machines;
  serversWithStaticIpv4 = lib.filter (machine: machine.staticIp4 != null) machines;
  serversWithStaticIpv6 = lib.filter (machine: machine.staticIp6 != null) machines;
in
{
  config.modules.dns.zones.${config.modules.dns.mainDomain} = lib.mkMerge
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

  config.modules.dns.zones = {
    # I use this domains for hosting random stuff with github pages
    "wirs.ing" = ''
      ; various github pages
      ofborg IN CNAME zebreus.github.io.
      search IN CNAME zebreus.github.io.
      second IN CNAME zebreus.github.io.
      coreboot IN CNAME zebreus.github.io.
      custom IN CNAME zebreus.github.io.
      rudelshopping IN CNAME zebreus.github.io.
      _github-pages-challenge-zebreus IN TXT ${quoteTxtEntry "3a57be146a6065e7abbae1a5783afa"}

      ; Custom VPS
      nowhere IN A 45.13.237.176
      nowhere IN AAAA 2a0e:97c0:711:11b::1
      *.nowhere IN A 45.13.237.176
      *.nowhere IN AAAA 2a0e:97c0:711:11b::1

      ; WebSocket-to-SSH proxy on blanderdash
      web.nowhere IN A 49.13.8.171
      web.nowhere IN AAAA 2a01:4f8:c013:29b1::1
    '';

    # I use this domains for hosting random stuff with github pages
    "essen.jetzt" = ''
      ; various github pages
      katzenohren IN CNAME zebreus.github.io.
      _github-pages-challenge-zebreus IN TXT ${quoteTxtEntry "efa5b694f67911424ba8ab8cd50321"}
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

    "darmfest.de" = ''
      ; google site verification
      @ IN TXT ${quoteTxtEntry "google-site-verification=MALeUxuBug7rgptrtijQWhfIWCJ_AraTZwS00xUnAXQ"}
    '';
  };
}
