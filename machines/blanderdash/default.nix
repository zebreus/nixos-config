{ ... }:
{
  imports = [
    ./networking.nix
    ./hardware-configuration.nix
    ../../modules
  ];

  system.stateVersion = "23.11";
  networking.hostName = "blanderdash";

  nix.settings = {
    max-jobs = 1;
    cores = 2;
  };
  # The containers leave about 5 GB, less than building the patched Stalwart
  # (../../modules/services/mail/stalwart.nix) needs.
  zramSwap.enable = true;
}
