# The server the unmanaged machines connect to. They aren't on the mesh's
# tunnels (../vpn), so it connects them to it.
import ../../helpers/meta-service.nix "vpnGateway" {
  cardinality = "atMostOne";
  hostFilter = machine: machine.isServer;
}
