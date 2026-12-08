{ ... }: {
  networking.nftables.enable = true;
  # Firewall is enabled by default, but I am setting it here to be explicit
  networking.firewall.enable = true;
  networking.firewall.rejectPackets = true;
  # The firewall checks the reverse path of both families (loose). systemd also
  # turns on the kernel's check for IPv4 on every interface, which drops too
  # much on our tunnels: they carry IPv4 without an IPv4 address, and there
  # even the loose check drops what arrives while the way back is another
  # interface. dn42's routes are often asymmetric, and babel's can be.
  boot.kernel.sysctl."net.ipv4.conf.*.rp_filter" = 0;
}
