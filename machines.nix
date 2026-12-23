# This file is the main config file for all hosts.
#
# It fills in the meta options (modules/helpers/machines.nix and
# modules/services/<svc>/meta.nix):
#   * meta.machines.<host> — the fleet topology and per-machine knobs.
#   * meta.services.<svc>  — which host(s) run each service, plus its config.
let
  publicKeys = import secrets/public-keys.nix;
in
{
  imports = [
    modules/helpers/machines.nix
  ];

  meta.machines = {
    kashenblade = {
      name = "kashenblade";
      address = 2;
      wireguardPublicKey = publicKeys.kashenblade_wireguard;
      staticIp4 = "167.235.154.30";
      staticIp6 = "2a01:4f8:c0c:d91f::1";
      sshPublicKey = publicKeys.kashenblade;
    };
    # Janeks laptop
    janek = {
      name = "janek";
      address = 4;
      wireguardPublicKey = publicKeys.janek_wireguard;
    };
    # Janeks server
    janek-proxmox = {
      name = "janek-proxmox";
      address = 5;
      wireguardPublicKey = publicKeys.janek-proxmox_wireguard;
    };
    # Janeks backup server
    janek-backup = {
      name = "janek-backup";
      address = 6;
      wireguardPublicKey = publicKeys.janek-backup_wireguard;
    };
    sempriaq = {
      name = "sempriaq";
      address = 7;
      wireguardPublicKey = publicKeys.sempriaq_wireguard;
      sshPublicKey = publicKeys.sempriaq;
      staticIp4 = "192.227.228.220";
    };

    blanderdash = {
      name = "blanderdash";
      address = 8;
      wireguardPublicKey = publicKeys.blanderdash_wireguard;
      sshPublicKey = publicKeys.blanderdash;
      staticIp4 = "49.13.8.171";
      staticIp6 = "2a01:4f8:c013:29b1::1";
    };
    prandtl = {
      name = "prandtl";
      address = 9;
      wireguardPublicKey = publicKeys.prandtl_wireguard;
      sshPublicKey = publicKeys.prandtl;
      workstation.enable = true;
      desktop.enable = true;
      auto-maintenance.cleanup = false;
    };
    glouble = {
      name = "glouble";
      address = 14;
      staticIp4 = "159.195.88.96";
      staticIp6 = "2a03:4000:20:19d::beef:face";
      wireguardPublicKey = publicKeys.glouble_wireguard;
      sshPublicKey = publicKeys.glouble;
    };
    # MARKER_MACHINE_CONFIGURATIONS
  };

  meta.services = {
    # Authoritative DNS: ns1 kashenblade, ns2 blanderdash (primary), ns3 sempriaq.
    dns = {
      hosts = {
        kashenblade.name = "ns1";
        blanderdash.name = "ns2";
        sempriaq.name = "ns3";
      };
      primary = "blanderdash";
    };

    # glouble's public addresses reach it through a tunnel, which lets no
    # incoming UDP through and carries packets of up to 1392 bytes.
    vpn.behindNat = [ "glouble" ];
    vpn.uplinkMtu.glouble = 1392;

    # The unmanaged machines reach the mesh through kashenblade.
    vpnGateway.host = "kashenblade";

    # The dn42 peering router.
    dn42Router.host = "kashenblade";

    monitoring.host = "kashenblade";
    homepage.host = "kashenblade";

    hermes = {
      host = "kashenblade";
      clients = [ "prandtl" ];
    };
    # nowhere stays off: the host its bridge connects to, nowhere.wirs.ing, is gone.

    ollama.hosts = [ "prandtl" ];

    # Restic backups to Backblaze B2. The endpoint must match the region of the
    # B2 account; all repos live in this single bucket, one prefix per repo.
    backup = {
      endpoint = "s3.eu-central-003.backblazeb2.com";
      bucket = "zebreus-backup";
    };

    mail = {
      host = "blanderdash";
      baseDomain = "zebre.us";
    };

    matrixZebreus = {
      host = "kashenblade";
      baseDomain = "zebre.us";
    };
    turn = {
      host = "kashenblade";
      baseDomain = "zebre.us";
    };
    matrixWirsing = {
      host = "kashenblade";
      baseDomain = "wirs.ing";
    };

    event-darmfest = {
      host = "blanderdash";
      baseDomains = [ "darmfest.de" ];
      primaryBaseDomain = "darmfest.de";
    };

    event-n50camp = {
      host = "blanderdash";
      # The camp's own domain; it only redirects, and carries the delegation
      # for the year's zone.
      baseDomain = "camp.n50.lat";
      primaryBaseDomain = "2026.camp.n50.lat";
    };

    besserestrichliste.host = "blanderdash";

    rudelshopping.host = "blanderdash";

    photos.host = "blanderdash";
    vaultwarden.host = "blanderdash";
    monica.host = "blanderdash";
    chaosdarmstadt.host = "blanderdash";
    essenJetzt.host = "blanderdash";
    homeassistant.host = "glouble";

    suckmoreOrg = {
      host = "blanderdash";
      enableCaching = false;
    };

    gulaschSites.host = "blanderdash";
  };
}
