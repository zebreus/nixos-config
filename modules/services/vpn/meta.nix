# The antibuilding mesh: every machine in meta.machines is on it, with WireGuard
# tunnels routed by babel. Its addresses come from our dn42 allocation, but it
# doesn't need dn42: ../dn42-router connects it to dn42, and ../dn42-local is
# what every machine needs to use that. Its only setting is the gateway for the
# unmanaged machines.
import ../../helpers/meta-service.nix "vpn" ({ config, lib, ... }: {
  cardinality = "none";
  extraServiceOptions.gateway = lib.mkOption {
    type = lib.types.nullOr (lib.types.enum (builtins.filter (h: config.meta.machines.${h}.isServer) (builtins.attrNames config.meta.machines)));
    default = null;
    description = "The machine that the unmanaged machines connect to on a single WireGuard interface, antibuilding99, with a shared preshared key.";
  };
  projectedOptions = {
    gateway = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      description = "Whether this machine is the gateway for the unmanaged machines.";
    };
    interface = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      description = "The name of the other machines' WireGuard interface to this one.";
    };
    peers = lib.mkOption {
      type = lib.types.listOf lib.types.raw;
      readOnly = true;
      description = "The machines this one has a WireGuard tunnel of its own to: the other managed machines, where at least one of the two has a static IP.";
    };
  };
  projectExtra = svcCfg: h: _assigned:
    let machine = config.meta.machines.${h}; in {
      gateway = svcCfg.gateway == h;
      interface = "antibuilding${toString machine.address}";
      peers = builtins.filter (other: other.name != h && other.managed && (machine.isServer || other.isServer)) (lib.attrValues config.meta.machines);
    };
})
