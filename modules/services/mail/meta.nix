import ../../helpers/meta-service.nix "mail" ({ lib, ... }: {
  cardinality = "atMostOne";
  config.baseDomain = lib.mkOption {
    type = lib.types.str;
    description = "The mail server's main domain: it is mail.<baseDomain>, and its accounts' addresses are at it. ./dns.nix serves the DNS records.";
  };
})
