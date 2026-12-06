import ../../helpers/meta-service.nix "event-n50camp" ({ lib, ... }: {
  cardinality = "atMostOne";
  config = {
    baseDomain = lib.mkOption {
      type = lib.types.str;
      description = "The camp's own domain, camp.n50.lat. It only redirects to the year's site and carries the delegation for it.";
    };
    primaryBaseDomain = lib.mkOption {
      type = lib.types.str;
      description = "The year's site, a zone of its own delegated from baseDomain. The apps are served here.";
    };
  };
})
