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
    cores = 6;
  };
  # The containers leave about 5 GB, less than building the patched Stalwart
  # (../../modules/services/mail/stalwart.nix) needs. As big as the memory,
  # because the builds filled half of it.
  zramSwap = {
    enable = true;
    memoryPercent = 100;
  };
}
