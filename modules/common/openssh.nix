{ pkgs, config, lib, ... }:
let
  motd = pkgs.stdenv.mkDerivation {
    name = "motd";
    src = null;
    phases = "installPhase";
    nativeBuildInputs = [ pkgs.figlet pkgs.toilet ];
    installPhase = ''
      mkdir -p $out/etc
      echo "" >> $out/etc/motd
      echo 'Welcome to ' | figlet -f term -w 60 -c >> $out/etc/motd
      echo '>>>>> ${lib.toUpper config.networking.hostName} <<<<<' | figlet -f ${pkgs.toilet}/share/figlet/future.tlf -w 60 -c | toilet -f term --gay >> $out/etc/motd
      echo "" >> $out/etc/motd
    '';
  };
in
{
  users.motdFile = "${motd}/etc/motd";
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = lib.mkForce "prohibit-password";
      PubkeyAcceptedKeyTypes = "ssh-ed25519-cert-v01@openssh.com,ssh-ed25519";
    };
    # The managed machines' host keys, under all their names.
    knownHosts = lib.listToAttrs (map
      (machine: lib.nameValuePair machine.name {
        hostNames = [ machine.name machine.fqdn machine.antibuildingIp6 ]
          ++ lib.optional machine.isServer machine.outsideFqdn
          ++ lib.filter (ip: ip != null) [ machine.staticIp4 machine.staticIp6 ];
        publicKey = machine.sshPublicKey;
      })
      config.meta.managedMachines);
  };

  programs.ssh.hostKeyAlgorithms = [
    "ssh-ed25519"
  ];
}
