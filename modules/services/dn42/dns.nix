{ lib, config, ... }:
let
  inherit (config.meta.services.dn42) host;
  inherit (import ../dns/helper.nix { inherit lib; }) zoneContent;
  machines = lib.attrValues config.meta.machines;
  # The names the tunnel peerings connect to.
  peerings = lib.filterAttrs (_: peering: peering.enable && !(peering ? neighbors)) (import ./peerings.nix);

  # A mesh IPv6 address ends in ::<address>, so its last 20 nibbles in the
  # ip6.arpa zone below are the digits of the address, reversed.
  reverseLabel = machine: lib.concatStringsSep "." (lib.reverseList (lib.stringToCharacters (lib.fixedWidthString 20 "0" (toString machine.address))));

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

  # The names of the mesh addresses in dn42, both ways.
  zones = {
    "antibuilding.dn42" = lib.concatMapStrings
      (machine: ''
        ${machine.name} IN AAAA ${machine.antibuildingIp6}
        ${machine.name} IN A ${machine.antibuildingIp4}
      '')
      machines;
    "zebreus.dn42" = "";
    "0.0.0.0.0.3.0.2.0.1.d.f.ip6.arpa" = lib.concatMapStrings
      (machine: ''
        ${reverseLabel machine} PTR ${machine.name}.antibuilding.dn42.
      '')
      machines;
    "128/27.179.20.172.in-addr.arpa" = lib.concatMapStrings
      (machine: ''
        ${toString (machine.address + 128)} PTR ${machine.name}.antibuilding.dn42.
      '')
      machines;
  };
in
{
  config.modules.dns.zones = lib.mkIf (host != null) (lib.mkMerge [
    {
      ${config.modules.dns.mainDomain} = ''
        ; Records for dn42 peerings
      '' + lib.concatMapStrings
        (name: ''
          ; Peering ${name} is running on ${host}
          ${name}.dn42 IN CNAME ${host}.outside
        '')
        (builtins.attrNames peerings);
    }
    (lib.mkIf config.meta.self.dns.enable (lib.mapAttrs (zone: records: lib.mkMerge [ (zoneContent zone nameservers) records ]) zones))
  ]);
}
