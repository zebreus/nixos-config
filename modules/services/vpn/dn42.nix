# The mesh is our network in dn42: its addresses are the ones we hold there.
# Once a router connects it to dn42 (../dn42), every machine resolves dn42's
# names through dn42's nameservers, which it reaches through the router, and
# trusts the dn42 CA. Our nameservers then also serve the mesh's names in dn42.
{ config, lib, ... }:
let
  inherit (config.meta) ipv4Prefix ipv6Prefix;
  inherit (import ../dns/helper.nix { inherit lib; }) zoneContent;
  machines = lib.attrValues config.meta.machines;

  # Our nameservers in dn42, at their mesh addresses.
  nameservers = map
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

  zones = {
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
in
{
  config = lib.mkIf (config.meta.services.dn42.host != null) {
    # From https://ca.dn42.us/crt/root-ca.crt
    security.pki.certificateFiles = [ ./dn42-ca.crt ];

    services.pdns-recursor = {
      serveRFC1918 = false;
      settings = {
        # The defaults from https://docs.powerdns.com/recursor/settings.html#dont-query,
        # minus the dn42 ranges.
        outgoing.dont_query = [
          "127.0.0.0/8"
          "10.0.0.0/8"
          "100.64.0.0/10"
          "169.254.0.0/16"
          "192.168.0.0/16"
          "172.16.0.0/12"
          "::1/128"
          "fc00::/7"
          "fe80::/10"
          "0.0.0.0/8"
          "192.0.0.0/24"
          "192.0.2.0/24"
          "198.51.100.0/24"
          "203.0.113.0/24"
          "240.0.0.0/4"
          "::/96"
          "::ffff:0:0/96"
          "100::/64"
          "2001:db8::/32"
          "!172.20.0.0/14"
          "!fc00::/7"
        ];
        recursor.forward_zones = builtins.map
          (zone: {
            zone = zone;
            # k.delegation-servers.dn42.
            # b.delegation-servers.dn42.
            # j.delegation-servers.dn42.
            # l.delegation-servers.dn42.
            forwarders = [ "fdcf:8538:9ad5:1111::2" "fd42:4242:2601:ac53::1" "fd42:5d71:219:0:216:3eff:fe1e:22d6" "fd86:bad:11b7:53::1" ];
          })
          [
            "dn42"
            "20.172.in-addr.arpa"
            "21.172.in-addr.arpa"
            "22.172.in-addr.arpa"
            "23.172.in-addr.arpa"
            "10.in-addr.arpa"
            "d.f.ip6.arpa"
          ];
      };
      # TODO: Generate this automatically from the dn42 registry
      luaConfig = ''
        -- dn42 DNSSEC trust anchors
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/dns/dn42
        addTA('dn42.', "64441 10 2 6dadda00f5986bd26fe4f162669742cf7eba07d212b525acac9840ee06cb2799")
        addTA('dn42.', "3096 10 2 b7c687a99bee60e172ea439bd2d3087b1d970916575db9c1cb591b7ee15d8cb1")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/172.20.0.0_16
        addTA('20.172.in-addr.arpa.', "64441 10 2 616c149633e93d963b0e8f738719630ea0a09f4aabe211b1fbb8fc9f51304027")
        addTA('20.172.in-addr.arpa.', "3096 10 2 6adf85efddf223c8747f1816b12b62feea0b9b1bdb65e7c809202f890a33740d")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/172.21.0.0_16
        addTA('21.172.in-addr.arpa.', "64441 10 2 4cc085716ba83f18df1a7fb9f9479d10327e3d30e222c7a197109c7560ae0368")
        addTA('21.172.in-addr.arpa.', "3096 10 2 506fd7f34aaad4df1b6cfa56fe8c00e157b1c32551c981def0c5fd8f65ab14ac")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/172.22.0.0_16
        addTA('22.172.in-addr.arpa.', "64441 10 2 383a8c2714d3da76f58cee4c54566566b336b2dfa219b965f7cb706d71c54356")
        addTA('22.172.in-addr.arpa.', "3096 10 2 5437ab49f1cd947d41c585c2cc9c357323013391b0e5f94784f99175142c3260")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/172.23.0.0_16
        addTA('23.172.in-addr.arpa.', "64441 10 2 e91c0281e705317968c76689e4f36bf2207c90bdfaad071693bb9a999d15778f")
        addTA('23.172.in-addr.arpa.', "3096 10 2 631b00ba00cf80a8300b356bcca2fde4c844f6ff707a2d98b4518c72e0643467")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inet6num/fd00::_8
        addTA('d.f.ip6.arpa.', "64441 10 2 9057500a3b6e09bf45a60ed8891f2e649c6812d5d149c45a3c560fa0a6195c49")
        addTA('d.f.ip6.arpa.', "3096 10 2 23fb364c82e6ed1c30b18c635f58dca58bbeb2e069bbd9d90ab9a90f66b948d2")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/172.31.0.0_16
        addTA('31.172.in-addr.arpa.', "64441 10 2 5f668f3083d65650ab5c4e9fccdddd0c8108e0fa4be39e161e6a58d1741c5b2d")
        addTA('31.172.in-addr.arpa.', "3096 10 2 4ab3c242fdfa6d84cbe83d5c9b0f9b431c6974dd18db32d08a2599ab1b816465")
        -- https://git.dn42.dev/dn42/registry/src/branch/master/data/inetnum/10.0.0.0_8
        addTA('10.in-addr.arpa.', "64441 10 2 8a39e9df85a73f1982e43c9139e095e8548451d2048d92c2703869ef8bfebbb4")
        addTA('10.in-addr.arpa.', "3096 10 2 1fa3673dc2cf9ffa82b429bf25405b44931460b7263a081d586cc61f003a10a2")
      '';
    };

    modules.dns.zones = lib.mkIf config.meta.self.dns.enable (lib.mapAttrs (zone: records: lib.mkMerge [ (zoneContent zone nameservers) records ]) zones);
  };
}
