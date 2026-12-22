# pkgs.stalwart_1, with JMAP identities for the addresses that accounts may
# send as by SMTP's rules, like the Gmail address, and JMAP sending through
# gmail-send (./stalwart-jmap-senders.patch).
#
# As no cache has it, the mail server builds it, in what its containers leave,
# about 5 GB: only with the RocksDB store, which it uses, with thin LTO, and one
# job at a time. Unconditional, so that pkgs does not depend on the config.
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
        # Cargo's -j, see cargoBuildHook.
        preBuild = "NIX_BUILD_CORES=1\n" + old.preBuild or "";
      });
    })
  ];
}
