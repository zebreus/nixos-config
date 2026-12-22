# pkgs.stalwart_1, with JMAP identities for the addresses that accounts may
# send as by SMTP's rules, like the Gmail address, and JMAP sending through
# gmail-send (./stalwart-jmap-senders.patch). No cache has it, so the mail
# server builds it, only with the RocksDB store, which is all it uses, and with
# thin LTO, which unlike upstream's fat LTO does not compile the whole program
# on one core. Unconditional, so that pkgs does not depend on the config.
{
  nixpkgs.overlays = [
    (final: prev: {
      stalwart_1 = prev.stalwart_1.overrideAttrs (old: {
        patches = old.patches or [ ] ++ [ ./stalwart-jmap-senders.patch ];
        cargoBuildFeatures = [ "rocks" ];
        env = old.env // {
          CARGO_PROFILE_RELEASE_LTO = "thin";
          CARGO_PROFILE_RELEASE_CODEGEN_UNITS = "16";
        };
      });
    })
  ];
}
