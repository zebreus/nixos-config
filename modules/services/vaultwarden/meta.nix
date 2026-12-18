import ../../helpers/meta-service.nix "vaultwarden" ({ lib, ... }: {
  cardinality = "atMostOne";
  config = {
    baseDomain = lib.mkOption {
      type = lib.types.str;
      default = "zebre.us";
      description = "Base domain for the Vaultwarden server";
    };
    subDomain = lib.mkOption {
      type = lib.types.str;
      default = "warden";
      description = "Subdomain for the Vaultwarden server";
    };
  };
})
