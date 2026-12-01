{ ... }: {
  # Keep the classic dbus-daemon. Recent nixpkgs defaults the implementation to
  # dbus-broker, which is flagged as a critical component change and blocks
  # `nixos-rebuild switch`. Pinning "dbus" avoids the switch inhibitor.
  services.dbus.implementation = "dbus";
}
