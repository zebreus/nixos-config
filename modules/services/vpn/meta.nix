# The antibuilding mesh: every machine in meta.machines is on it, with WireGuard
# tunnels routed by babel. Its addresses come from our dn42 allocation, but it
# doesn't need dn42: ../dn42-router connects it to dn42, and ../dn42-local is
# what every machine needs to use that. The unmanaged machines have no tunnels
# of their own, they share one to ../vpn-gateway.
import ../../helpers/meta-service.nix "vpn" ({ config, lib, ... }: {
  cardinality = "none";
  extraServiceOptions.behindNat = lib.mkOption {
    type = lib.types.listOf (lib.types.enum (lib.attrNames config.meta.machines));
    default = [ ];
    description = "Machines with a public address whose router doesn't forward their WireGuard ports. They connect to the others like machines without a public address.";
  };
  projectedOptions = {
    interface = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "The name of the other machines' WireGuard interface to this one.";
    };
    reachable = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      description = "Whether the other machines can connect to this one's WireGuard tunnels: it has a public address, and it isn't behind NAT.";
    };
    peers = lib.mkOption {
      type = lib.types.listOf lib.types.raw;
      readOnly = true;
      description = "The machines this one has a WireGuard tunnel of its own to: the other managed machines, where at least one of the two is reachable.";
    };
  };
  projectExtra = svcCfg: h: _assigned:
    let
      reachable = machine: machine.isServer && !(lib.elem machine.name svcCfg.behindNat);
      machine = config.meta.machines.${h};
    in
    {
      interface = "antibuilding${toString machine.address}";
      reachable = reachable machine;
      peers = builtins.filter (other: other.name != h && other.managed && (reachable machine || reachable other)) (lib.attrValues config.meta.machines);
    };
})
