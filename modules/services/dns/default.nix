# The DNS module: the option every service writes its zones into, the zones
# themselves (./dns.nix), and the knot server that serves them.
{ lib, config, pkgs, ... }:
let
  # The authoritative DNS servers are exactly the hosts assigned to the dns
  # service. They answer on all their addresses, and talk to each other over
  # the mesh first.
  servers = map (name: config.meta.machines.${name}) (builtins.attrNames config.meta.services.dns.hosts);
  addresses = machine: lib.filter (address: address != null)
    [ machine.antibuildingIp6 machine.antibuildingIp4 machine.staticIp6 machine.staticIp4 ];
  secondaries = lib.filter (machine: machine.dns.secondary) servers;
  thisServer = config.meta.self;

  knotZonesEnv = pkgs.buildEnv {
    name = "knot-zones";
    paths = (lib.mapAttrsToList (name: value: pkgs.writeTextDir "${name}.zone" value) config.modules.dns.zones);
  };
in
{
  imports = [ ./dns.nix ];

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

  config = lib.mkIf thisServer.dns.enable {
    age.secrets.knot_transport_key = { };

    # knot in a gVisor sandbox. The host forwards 53 on all of its addresses,
    # and the guest sees the real peers, which the ACL below relies on.
    isocon.knot = {
      tcpPorts = [{ port = 53; mode = "global"; ipv6 = true; }];
      udpPorts = [{ port = 53; mode = "global"; ipv6 = true; }];
      # Transfers and notifies between the servers, over the mesh first.
      outgoingTcpPorts = [{ port = 53; internal = true; }];
      outgoingUdpPorts = [{ port = 53; internal = true; }];
      persist = [{
        path = "/var/lib/knot";
        # The DNSSEC keys, which only the primary has. knot rebuilds the rest
        # from the zones.
        backup = thisServer.dns.primary;
        backupPaths = [ "/var/lib/knot/keys" ];
      }];
      credentials.knot_transport_key = config.age.secrets.knot_transport_key.path;
      config.systemd.services.knot.serviceConfig.LoadCredential = [ "knot_transport_key" ];
      config.services.knot = {
        enable = true;
        keyFiles = [ "/run/credentials/knot.service/knot_transport_key" ];
        settings = {
          remote = map
            (machine: {
              id = machine.name;
              key = "knot_transfer_key";
              address = map (address: "${address}@53") (addresses machine);
            })
            servers;

          server.listen = map (address: "${address}@53") [ config.isocon.knot.address4 config.isocon.knot.address6 ];
          log.syslog.any = "info";
          # The zone files are in the store, so knot never writes them.
          template.default.zonefile-sync = -1;

          # The secondaries pull the zones from the primary when it notifies them.
          acl = [{
            id = "antibuilding";
            key = "knot_transfer_key";
            address = lib.concatMap addresses servers;
            action = [ "transfer" "notify" ];
          }];
          policy = [{
            id = "normal-signatures";
            signing-threads = 2;
            algorithm = "ECDSAP256SHA256";
            zsk-lifetime = "17d";
            ksk-lifetime = "0";
            reproducible-signing = true;
          }];

          zone = lib.mapAttrs
            (name: _: {
              acl = [ "antibuilding" ];
              journal-content = "all";
            } // (if thisServer.dns.primary then {
              storage = knotZonesEnv;
              file = "${name}.zone";
              zonefile-load = "difference-no-serial";
              serial-policy = "dateserial";
              notify = map (machine: machine.name) secondaries;
              dnssec-signing = true;
              dnssec-policy = "normal-signatures";
            } else {
              master = [ config.meta.services.dns.primary ];
              zonefile-load = "none";
            }))
            config.modules.dns.zones;
        };
      };
    };

    # pasta's port for 53, see isocon's tcpPorts.
    networking.firewall.allowedTCPPorts = [ 30053 ];
    networking.firewall.allowedUDPPorts = [ 30053 ];
  };
}
