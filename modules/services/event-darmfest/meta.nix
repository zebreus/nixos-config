import ../../helpers/meta-service.nix "event-darmfest" ({ lib, ... }: {
  cardinality = "atMostOne";
  config = {
    # All base domains the event is reachable under. Every HTTP service is
    # served on all of these; services that cannot serve multiple domains are
    # served on primaryBaseDomain and the secondaries redirect to it.
    baseDomains = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Base domains for the darmfest event.";
    };
    primaryBaseDomain = lib.mkOption {
      type = lib.types.str;
      description = "Canonical base domain for the darmfest event. Secondaries redirect here for services that cannot serve multiple domains.";
    };
  };
})
