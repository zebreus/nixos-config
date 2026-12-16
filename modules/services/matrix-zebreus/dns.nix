{ lib, config, ... }:
let
  staticRecord = subdomain: { staticIp4, staticIp6, ... }: (
    (if staticIp4 == null then "" else ''
      ${subdomain} IN A ${staticIp4}
    '')
    +
    (if staticIp6 == null then "" else ''
      ${subdomain} IN AAAA ${staticIp6}
    '')
  );

  inherit (config.meta.services.matrixZebreus) host baseDomain;
  server = config.meta.machines.${host};
in
{
  config.modules.dns.zones = lib.mkIf (host != null) {
    ${baseDomain} = ''
      ; Records for matrix/synapse
    '' +
    (staticRecord "@" server) +
    (staticRecord "element" server) +
    (staticRecord "matrix" server) +
    # Where Signal and WhatsApp get linked to @inbox, and Hermes reads them.
    (staticRecord "inbox" server);
  };
}
