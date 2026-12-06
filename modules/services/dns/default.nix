# The DNS module: the zone option every service writes into, the nameservers
# and the records they all share, plus the knot server that serves the zones.
{ lib, config, ... }:
let
  inherit (import ./helper.nix { inherit lib; }) zoneContent;
  # Our nameservers, by their names in the main domain.
  nameservers = map
    (name:
      let machine = config.meta.machines.${name}; in {
        name = "${machine.dns.name}.${config.modules.dns.mainDomain}";
        ip4 = machine.staticIp4;
        ip6 = machine.staticIp6;
        inherit (machine.dns) primary;
      })
    (builtins.attrNames config.meta.services.dns.hosts);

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
    # N50 camp under the n50.lat org domain, and its year as a zone of its own
    # delegated from it (see services/event-n50camp)
    "camp.n50.lat"
    "2026.camp.n50.lat"
    # Static gulasch.site web properties (see services/gulasch-sites/dns.nix)
    "gulasch.site"
    # Parody of suckless.org (see services/suckmore-org/dns.nix)
    "suckmore.org"
  ];
in
{
  imports = [
    ./externally-managed.nix
    ./knot.nix
    ./machines.nix
  ];
  options = {
    modules.dns.zones = lib.mkOption {
      default = { };
      description = "DNS zones";
      type = with lib.types; attrsOf (lines);
      example = {
        "antibuild.ing" = ''
          @ IN A 1.1.1.1
        '';
        "zeb.rs" = ''
          @ IN A 1.1.1.1
        '';
      };
    };
    modules.dns.mainDomain = lib.mkOption {
      default = config.meta.domain;
      description = "The main domain for internal services. Used for stuff like nameservers.";
      type = lib.types.str;
    };
  };

  config.modules.dns.zones = lib.genAttrs managedZones (zone: zoneContent zone nameservers);
}
