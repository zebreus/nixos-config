{ ... }:
{
  imports = [
    ./auto-maintenance.nix
    ./boot.nix
    ./cli-programs.nix
    ./dbus.nix
    ./dns-resolver.nix
    ./fail2ban.nix
    ./firewall.nix
    ./git.nix
    ./host_keys.nix
    ./locales.nix
    ./nginx.nix
    ./nix.nix
    ./openssh.nix
    ./root.nix
    ./tmp.nix
    ./zsh.nix
  ];
}
