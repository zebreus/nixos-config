# The bridge. Deploys build it on the mail server, so it builds nothing else:
# its tests, clippy and rustfmt are in passthru.tests.
{ lib, rustPlatform, pkg-config, aws-lc, clippy, rustfmt }:

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "gmail-send";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Cargo.toml ./Cargo.lock ./src ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  # For rustls.
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ aws-lc ];
  doCheck = false;

  passthru.tests.cargo = finalAttrs.finalPackage.overrideAttrs (previous: {
    pname = "gmail-send-tests";
    nativeBuildInputs = previous.nativeBuildInputs ++ [ clippy rustfmt ];
    buildPhase = ''
      cargo fmt --check
      cargo clippy --all-targets --offline -- --deny warnings
    '';
    doCheck = true;
    installPhase = "touch $out";
  });

  meta = {
    description = "Sends the mails that Stalwart hands over in an MTA hook through the Gmail API";
    license = lib.licenses.agpl3Plus;
    mainProgram = "gmail-send";
  };
})
