{ config, lib, ... }:
let
  # The machines that run the proxy (./proxy.nix).
  machines = config.meta.managedMachines;
  thisMachine = config.meta.self;
  port = 15000;
  proxyPort = 18000;
in
{
  # proxy.nix runs on every machine and answers the frontend from bird.
  imports = [
    ./dns.nix
    ./proxy.nix
  ];

  config = lib.mkIf thisMachine.bird-lg.enable {
    # The frontend runs in a gVisor sandbox. It asks every machine's bird-lg
    # proxy on the mesh, this one's included, and whois servers.
    isocon.bird-lg = {
      tcpPorts = [{ inherit port; }];
      outgoingTcpPorts = [
        { port = 53; }
        { port = 43; }
        { port = proxyPort; local = true; internal = true; global = false; }
      ];
      config.services.bird-lg.frontend = {
        domain = "lg.${config.meta.domain}";
        enable = true;
        servers = (builtins.map (machine: machine.name) machines);
        protocolFilter = [ "bgp" "static" "babel" ];
        listenAddresses = "0.0.0.0:${toString port}";
        inherit proxyPort;
        navbar = {
          brand = "Antibuilding";
        };
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts = {
        "lg.${config.meta.domain}" = {
          forceSSL = true;
          enableACME = true;
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString port}";
            proxyWebsockets = true;
          };
        };
      };
    };
  };
}
