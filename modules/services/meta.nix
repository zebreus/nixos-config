# The meta service declarations. Imported by modules/helpers/machines.nix, so
# they exist wherever the meta config (machines.nix), which sets every
# meta.services.<svc>, is used.
{
  imports = [
    ./backup/meta.nix
    ./besserestrichliste/meta.nix
    ./chaosdarmstadt/meta.nix
    ./dn42-router/meta.nix
    ./dns/meta.nix
    ./essen-jetzt/meta.nix
    ./event-darmfest/meta.nix
    ./gulasch-sites/meta.nix
    ./hermes/meta.nix
    ./homepage/meta.nix
    ./homeassistant/meta.nix
    ./mail/meta.nix
    ./matrix-zebreus/meta.nix
    ./matrix-wirsing/meta.nix
    ./turn/meta.nix
    ./monica/meta.nix
    ./monitoring/meta.nix
    ./event-n50camp/meta.nix
    ./nowhere/meta.nix
    ./ollama/meta.nix
    ./photos/meta.nix
    ./rudelshopping/meta.nix
    ./suckmore-org/meta.nix
    ./vaultwarden/meta.nix
    ./vpn/meta.nix
    ./vpn-gateway/meta.nix
  ];
}
