# The Hermes agent of Nous Research. Its gateway runs on the host, and the
# desktop application on the clients connects to it over the mesh.
import ../../helpers/meta-service.nix "hermes" ({ config, lib, ... }: {
  cardinality = "atMostOne";
  extraServiceOptions.clients = lib.mkOption {
    type = lib.types.listOf (lib.types.enum (lib.attrNames config.meta.machines));
    default = [ ];
    description = "The machines with the desktop application.";
  };
  projectedOptions.client = lib.mkOption {
    type = lib.types.bool;
    readOnly = true;
    description = "Whether this machine has the desktop application.";
  };
  projectExtra = svcCfg: h: _assigned: { client = lib.elem h svcCfg.clients; };
})
