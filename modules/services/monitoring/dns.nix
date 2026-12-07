{ lib, config, ... }:
let
  # monitoring is exactlyOne, so the service always names exactly one host.
  grafanaServer = config.meta.machines.${config.meta.services.monitoring.host};
in
{
  config.modules.dns.zones.${config.modules.dns.mainDomain} = ''
    ; Entries for grafana and its looking glass
    grafana IN A ${grafanaServer.staticIp4}
    grafana IN AAAA ${grafanaServer.staticIp6}
    lg IN A ${grafanaServer.staticIp4}
    lg IN AAAA ${grafanaServer.staticIp6}
  '';
}
