# The homepage at the bare main domain. Needs global reachability, so it can
# only be assigned to a machine with both static IPs.
import ../../helpers/meta-service.nix "homepage" {
  cardinality = "atMostOne";
  hostFilter = machine: machine.staticIp4 != null && machine.staticIp6 != null;
}
