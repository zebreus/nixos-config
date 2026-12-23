import ../../helpers/meta-service.nix "monica" ({ lib, ... }: {
  cardinality = "atMostOne";
  config = {
    baseDomain = lib.mkOption {
      type = lib.types.str;
      default = "zebre.us";
      description = "Base domain for Monica";
    };
    subDomain = lib.mkOption {
      type = lib.types.str;
      default = "monica";
      description = "Subdomain for Monica";
    };
  };
})
