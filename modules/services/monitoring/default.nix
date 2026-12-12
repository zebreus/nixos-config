{ config, lib, ... }:
let
  thisMachine = config.meta.self;
  exporters = config.services.prometheus.exporters;
  machines = config.meta.managedMachines;
  domain = "grafana.${config.meta.infraDomain}";

  # One target per machine, labelled with the machine's name.
  mkJob = job_name: port: machines: {
    inherit job_name;
    static_configs = map
      (machine: {
        targets = [ "[${machine.antibuildingIp6}]:${toString port}" ];
        labels.machine = machine.name;
      })
      machines;
  };
in
{
  # The other files run on every machine: the exporters and the firewall
  # rule that lets the monitoring host scrape them.
  imports = [
    ./acme-metrics.nix
    ./dns.nix
    ./looking-glass.nix
    ./node-exporter.nix
    ./scrape-target.nix
  ];

  config = lib.mkIf thisMachine.monitoring.enable {
    age.secrets = {
      grafana_secret_key = { };
      grafana_admin_password = { };
    };

    # Grafana, Prometheus and the OpenTelemetry Collector run in a gVisor
    # sandbox, which may only connect to the exporters' ports, on the mesh.
    isocon.monitoring = {
      tcpPorts = [
        { port = 2342; ipv6 = true; }
        # The collector, for the fleet (see the firewall below).
        { port = 4318; mode = "global"; ipv4 = false; ipv6 = true; }
      ];
      outgoingTcpPorts = map (port: { inherit port; local = true; internal = true; global = false; }) [ exporters.node.port exporters.bird.port exporters.postfix.port 9325 9641 ];
      outgoingUdpPorts = [ ];
      persist = [{ path = "/var/lib/grafana"; } { path = "/var/lib/prometheus2"; }];
      credentials = {
        secret_key = config.age.secrets.grafana_secret_key.path;
        admin_password = config.age.secrets.grafana_admin_password.path;
      };
      config = { config, pkgs, ... }: {
        systemd.services.grafana.serviceConfig.LoadCredential = [ "secret_key" "admin_password" ];
        services.grafana = {
          enable = true;
          declarativePlugins = [ pkgs.grafanaPlugins.prometheus ];
          settings = {
            server = {
              inherit domain;
              http_port = 2342;
              http_addr = "::";
            };
            security = {
              secret_key = "$__file{/run/credentials/grafana.service/secret_key}";
              admin_password = "$__file{/run/credentials/grafana.service/admin_password}";
            };
          };
          provision = {
            enable = true;
            datasources.settings.datasources = [
              {
                type = "prometheus";
                isDefault = true;
                name = "prometheus";
                uid = "prometheus";
                url = "http://localhost:${toString config.services.prometheus.port}";
              }
            ];
            dashboards.settings.providers = [
              {
                name = "My Dashboards";
                options.path = "${./dashboards}";
              }
            ];
          };
        };

        services.prometheus = {
          enable = true;
          listenAddress = "127.0.0.1";
          # For the collector's metrics.
          extraFlags = [ "--web.enable-otlp-receiver" ];
          retentionTime = "99y";
          scrapeConfigs = [
            (mkJob "node" exporters.node.port machines)
            (mkJob "bird" exporters.bird.port machines)
            (mkJob "postfix" exporters.postfix.port (lib.filter (machine: machine.mail.enable) machines))
            (mkJob "turn" 9641 (lib.filter (machine: machine.turn.enable) machines))
            # The bird of the dn42 router's container (../dn42-router).
            (mkJob "dn42" 9325 (lib.filter (machine: machine.dn42Router.enable) machines))
            {
              job_name = "prometheus";
              static_configs = [{ targets = [ "localhost:${toString config.services.prometheus.port}" ]; }];
            }
          ];
        };

        # Where services that push OTLP send it, like Hermes. Prometheus gets
        # the metrics; traces and logs need their own stores first.
        services.opentelemetry-collector = {
          enable = true;
          settings = {
            receivers.otlp.protocols.http.endpoint = "[::]:4318";
            exporters."otlp_http/prometheus".endpoint = "http://localhost:${toString config.services.prometheus.port}/api/v1/otlp";
            service.pipelines.metrics = {
              receivers = [ "otlp" ];
              exporters = [ "otlp_http/prometheus" ];
            };
          };
        };
      };
    };

    services.nginx = {
      enable = true;
      virtualHosts.${domain} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          proxyPass = "http://[::1]:2342";
          proxyWebsockets = true;
        };
      };
    };
    networking.firewall.extraInputRules = ''
      ip6 saddr { ${lib.concatMapStringsSep ", " (machine: machine.antibuildingIp6) machines} } tcp dport 4318 accept
    '';
  };
}
