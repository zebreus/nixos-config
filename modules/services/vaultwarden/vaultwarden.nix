# pkgs.vaultwarden, also passing the flag for the Android app's autofill
# improvements to the clients. Among them, the app reads the site of Chrome's
# basic auth prompts again (bitwarden/android#7670). Vaultwarden only passes the
# flags it knows, and it does not know this one yet.
{
  nixpkgs.overlays = [
    (final: prev: {
      vaultwarden = prev.vaultwarden.overrideAttrs (old: {
        postPatch = old.postPatch or "" + ''
          substituteInPlace src/config.rs --replace-fail \
            '"enable-basic-auth-response",' \
            '"enable-basic-auth-response", "pm-47903-mobile-autofill-improvements-v1",'
        '';
      });
    })
  ];
}
