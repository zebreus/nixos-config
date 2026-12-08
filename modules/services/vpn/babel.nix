# Routes the mesh with babel, over the tunnels of ./wireguard.nix.
{ config, lib, ... }:
let
  thisMachine = config.meta.self;
in
{
  config = {
    networking.firewall.interfaces = lib.genAttrs (map (machine: machine.vpn.interface) config.meta.self.vpn.peers) (_: {
      allowedUDPPorts = [ 6696 ];
    });

    # Some protocol continously accumulates memory until the system runs out of memory. I spend 2 hours trying to debug it but was not able to fix it. So for now we just limit the memory usage for the bird service.
    # TODO: Find a proper solution
    systemd.services.bird.serviceConfig = {
      MemoryMax = "40%";
      MemoryAccounting = "true";
    };

    services.bird = {
      enable = true;
      autoReload = true;
      config = lib.mkOrder 1 ''
        timeformat protocol iso long;
        # # Enable a lot of logging
        # log syslog {info, warning,error,fatal,trace, debug, remote, auth };
        # debug protocols { states, routes, filters, interfaces, events, packets };
        # debug tables all;
        # debug channels all;

        define OWNIP = ${thisMachine.antibuildingIp4};
        define OWNIPv6 = ${thisMachine.antibuildingIp6};

        router id OWNIP;

        # Babel hands out its own and static routes, and routes of other
        # protocols marked with this, like the few routes the dn42 router
        # learns from outside dn42.
        attribute bool to_mesh;

        # Disable automatically generating direct routes to all network interfaces.
        protocol direct {
            disabled;
        }
        protocol device {}

        # bird hears about its own route changes on one netlink socket. When a
        # session brings in all of dn42 at once (about 2900 routes in 2026), the
        # kernel's default buffer overflows, and the routes are only complete
        # after the next scan. 32 MiB fit several times that many messages.
        #
        # BIRD 3 (up to at least 3.4) skips a new or changed route if its ID
        # was in the kernel at the last scan. Route IDs are reused as soon as
        # routes go away, so most changes only reach the kernel with the next
        # scan. A scan of the full dn42 table takes a few milliseconds.
        protocol kernel {
            scan time 2;
            netlink rx buffer 33554432;
            ipv6 {
                import none;
                export filter {
                    if source = RTS_STATIC then reject;
                    krt_prefsrc = OWNIPv6;
                    accept;
                };
            };
        };
        protocol kernel {
            scan time 2;
            netlink rx buffer 33554432;
            ipv4 {
                import none;
                export filter {
                    if source = RTS_STATIC then reject;
                    krt_prefsrc = OWNIP;
                    accept;
                };
            };
        }

        # Add a static route to self
        protocol static antibuilding${builtins.toString thisMachine.address}_v6 {
            route ${thisMachine.antibuildingIp6}/128 via "antibuilding";
            ipv6 {
                import all;
            };
        }
        protocol static antibuilding${builtins.toString thisMachine.address}_v4 {
            route ${thisMachine.antibuildingIp4}/32 via "antibuilding";
            ipv4 {
                import all;
            };
        }

        protocol babel {
            # A restarted BIRD starts over with its sequence numbers, so its
            # peers would reject its routes for minutes. With a new router ID
            # on every start, they take it for a new router instead.
            randomize router id yes;
            interface "antibuilding*" {
                type tunnel;
                # A link counts as down once 5 of its last 16 hellos are
                # missing (bird's default limit), so babel notices a lost
                # machine after about 5 s, and a few lost packets on the long
                # links don't take them down.
                hello interval 1 s;
            };
            ipv4 {
                import filter {
                  if source !~ [RTS_BABEL, RTS_STATIC, RTS_BGP] then {
                    reject;
                  }

                  accept;
                };
                export filter {
                  if source !~ [RTS_BABEL, RTS_STATIC] && !defined(to_mesh) then {
                    reject;
                  }

                  accept;
                };
            };
            ipv6 {
                import filter {
                  if source !~ [RTS_BABEL, RTS_STATIC, RTS_BGP] then {
                    reject;
                  }
                  
                  accept;
                };
                export filter {
                  if source !~ [RTS_BABEL, RTS_STATIC] && !defined(to_mesh) then {
                    reject;
                  }

                  accept;
                };
            };
        }
      '';
    };
  };
}
