{ lib, config, ... }:
let
  inherit (import ./helper.nix { inherit lib; }) zoneContent;
  # The authoritative DNS servers are exactly the hosts assigned to the dns service.
  machinesThatAreAuthoritativeDnsServers = builtins.map
    (name: config.meta.machines.${name})
    (builtins.attrNames config.meta.services.dns.hosts);
  thisServer = config.meta.self;

  managedZones = [
    config.meta.domain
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
    # N50 camp under the n50.lat org domain (delegated subzone)
    "camp.n50.lat"
    # Static gulasch.site web properties (see services/gulasch-sites/dns.nix)
    "gulasch.site"
    # Parody of suckless.org (see services/suckmore-org/dns.nix)
    "suckmore.org"
  ];

in
{
  config.modules.dns.zones = lib.mkIf thisServer.dns.enable (lib.genAttrs managedZones (zone: zoneContent zone (map
    (machine: {
      name = machine.dns.name + "." + config.modules.dns.mainDomain;
      ip4 = machine.staticIp4;
      ip6 = machine.staticIp6;
      primary = machine.dns.primary;
    })
    machinesThatAreAuthoritativeDnsServers)));
}
