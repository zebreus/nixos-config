# The WebSocket bridge to nowhere.<baseDomain>, so a browser can reach its SSH.
# Needs global reachability, so it can only be assigned to a machine with both
# static IPs.
import ../../helpers/meta-service.nix "nowhere" ({ lib, ... }: {
  cardinality = "atMostOne";
  hostFilter = machine: machine.staticIp4 != null && machine.staticIp6 != null;
  config.baseDomain = lib.mkOption {
    type = lib.types.str;
    default = "wirs.ing";
    description = "The domain nowhere and its names live under.";
  };
})
