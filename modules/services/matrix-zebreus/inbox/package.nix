{ rustPlatform, pkg-config, aws-lc, sqlite }:

rustPlatform.buildRustPackage {
  pname = "inbox";
  version = "0.1.0";
  src = builtins.path { path = ./.; filter = path: _: baseNameOf path != "target"; };
  cargoLock.lockFile = ./Cargo.lock;
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ aws-lc sqlite ];
  meta.mainProgram = "inbox";
}
