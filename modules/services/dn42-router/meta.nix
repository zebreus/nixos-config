# The dn42 peering router: it has all enabled peerings (./peerings.nix) and
# hands their routes to the rest of the mesh. Its peers reach it at its static
# IPs.
import ../../helpers/meta-service.nix "dn42Router" {
  cardinality = "atMostOne";
  hostFilter = machine: machine.isServer;
}
