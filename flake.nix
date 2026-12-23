{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nixpkgs-small.url = "github:nixos/nixpkgs/nixos-unstable-small";
    home-manager = {
      url = "github:zebreus/home-manager?ref=init-secret-service";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:zebreus/disko/inode-options-for-bcachefs-subvolumes";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    geheimnix = {
      url = "github:zebreus/geheimnix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    # nixpkgs' Stalwart module for Stalwart 1.x, from NixOS/nixpkgs#552103,
    # until that's merged.
    stalwart-module = {
      url = "github:0x57e11a/nixpkgs/08a36c119ac8efd245bcca35d6955d83b5cabf3c";
      flake = false;
    };
    gnome-online-accounts-config = {
      url = "github:zebreus/gnome-online-accounts-config";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    nixos-wallpaper = {
      url = "github:zebreus/nixos-dark-wallpaper";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    besserestrichliste = {
      url = "github:zebreus/besserestrichliste";
      # Prisma engines is currently not compatible with the rust version in the latest nixpkgs
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.1.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixvirt = {
      url = "github:zebreus/NixVirt/dnsmasq-passthrough";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    suckmore-org = {
      url = "github:zebreus/suckmore-org";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    n50-camp = {
      url = "github:zebreus/n50-camp";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    darmfest2000 = {
      url = "github:zebreus/darmfest2000";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    gulasch-site = {
      url = "github:zebreus/gulasch-site";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    rudelshopping = {
      url = "github:zebreus/rudelshopping";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    air-nix = {
      url = "github:zebreus/air-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      # Not our nixpkgs: its packages patch patchelf for the version in its own.
      inputs.home-manager.follows = "home-manager";
    };
    inbox = {
      url = "github:zebreus/inbox";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    monica-nixos = {
      url = "github:zebreus/monica-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # With the history that upstream's backfill drops, like edits and votes.
    mautrix-signal = {
      url = "github:zebreus/mautrix-signal";
      flake = false;
    };
    mautrix-whatsapp = {
      url = "github:zebreus/mautrix-whatsapp";
      flake = false;
    };
    maki = {
      url = "github:tontinton/maki/v0.7.4";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { nixpkgs
    , nixpkgs-small
    , home-manager
    , disko
    , geheimnix
    , stalwart-module
    , gnome-online-accounts-config
    , nixos-wallpaper
    , besserestrichliste
    , lanzaboote
    , nixvirt
    , suckmore-org
    , n50-camp
    , darmfest2000
    , gulasch-site
    , rudelshopping
    , air-nix
    , hermes-agent
    , inbox
    , monica-nixos
    , mautrix-signal
    , mautrix-whatsapp
    , maki
    , ...
    }:
    let
      overlays = [
        inbox.overlays.default
        monica-nixos.overlays.default
        (
          final: prev:
            {
              geheimnix = geheimnix.packages.${prev.stdenv.hostPlatform.system}.default;
              nixos-wallpaper = nixos-wallpaper.packages.${prev.stdenv.hostPlatform.system}.default;
              nginxStable = nixpkgs-small.legacyPackages.${prev.stdenv.hostPlatform.system}.nginxStable;
              # With its optional integrations, like voice or Matrix: under Nix it
              # can't install them when they're first used.
              hermes-agent = hermes-agent.packages.${prev.stdenv.hostPlatform.system}.default;
              # Its skills are only in its source.
              hermes-agent-source = hermes-agent.outPath;
              maki = maki.packages.${prev.stdenv.hostPlatform.system}.default;
              mautrix-signal = prev.mautrix-signal.overrideAttrs { src = mautrix-signal; };
              mautrix-whatsapp = prev.mautrix-whatsapp.overrideAttrs { src = mautrix-whatsapp; };
              gmail-send = final.callPackage ./modules/services/mail/gmail-send/package.nix { };
            }
        )
      ];
      pkgs = import nixpkgs {
        inherit overlays;
        system = "x86_64-linux";
      };
      publicKeys = import secrets/public-keys.nix;

      # Add some extra packages to nixpkgs
      overlayNixpkgs =
        { config, pkgs, ... }:
        {
          nixpkgs.overlays = overlays;
        };

      lib = nixpkgs.lib.extend (
        self: super: { inherit (nixvirt.lib) domain pool network volume xml; }
      );
    in
    {
      nixosConfigurations =
        let
          extraModules = [
            geheimnix.nixosModules.default
            overlayNixpkgs
            home-manager.nixosModules.home-manager
            gnome-online-accounts-config.nixosModules.default
            {
              disabledModules = [ "services/mail/stalwart.nix" ];
              imports = map (file: "${stalwart-module}/nixos/modules/services/mail/stalwart/${file}") [ "default.nix" "provision.nix" ];
              # Its documentation is missing from our nixpkgs' redirects.
              documentation.nixos.checkRedirects = false;
            }
            besserestrichliste.nixosModules.aarch64-linux.default
            suckmore-org.nixosModules.default
            gulasch-site.nixosModules.default
            rudelshopping.nixosModules.aarch64-linux.default
            air-nix.nixosModules.default
            n50-camp.nixosModules.default
            darmfest2000.nixosModules.default
            hermes-agent.nixosModules.default
            inbox.nixosModules.default
            monica-nixos.nixosModules.default
          ];
          commonModules = [
            { age.secretsPath = ./secrets; }
            ./machines.nix
            ./modules/helpers/isocon
          ];
        in
        {
          kashenblade = lib.nixosSystem {
            inherit extraModules;
            system = "aarch64-linux";
            modules = [
              ./machines/kashenblade
              # {
              #   services.air-server = {
              #     enable = true;
              #     domain = "zeb.rs";
              #     openRegistration = true;
              #     nginx = {
              #       # no ACME endpoint inside the test VM
              #       enableACME = true;
              #       forceSSL = true;
              #     };
              #   };
              # }
            ] ++ commonModules;
          };
          blanderdash = lib.nixosSystem {
            inherit extraModules;
            system = "aarch64-linux";
            modules = [
              ./machines/blanderdash

            ] ++ commonModules;
          };
          sempriaq = lib.nixosSystem {
            inherit extraModules;
            system = "x86_64-linux";
            modules = [ ./machines/sempriaq ] ++ commonModules;
          };
          glouble = lib.nixosSystem {
            inherit extraModules;
            system = "x86_64-linux";
            modules = [
              disko.nixosModules.disko
              # lanzaboote.nixosModules.lanzaboote
              nixvirt.nixosModules.default

              ./machines/glouble
            ] ++ commonModules;
          };
          prandtl = lib.nixosSystem {
            inherit extraModules;
            system = "x86_64-linux";
            modules = [
              disko.nixosModules.disko
              lanzaboote.nixosModules.lanzaboote
              nixvirt.nixosModules.default
              ./machines/prandtl
            ] ++ commonModules;
          };
          # MARKER_NIXOS_CONFIGURATIONS

          # Template for Hetzner servers, to be used with the deploy-hosts script.
          hetzner-template = lib.nixosSystem {
            system = "aarch64-linux";
            modules = [
              disko.nixosModules.disko
              geheimnix.nixosModules.default
              { age.secretsPath = ./secrets; }
              ./machines/hetzner-template
            ];
          };

          # ISO image for a up-to-date NixOS installer
          installer = lib.nixosSystem {
            system = "x86_64-linux";
            modules = [
              "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
              (
                { pkgs, ... }:
                {
                  # networking.wireless.enable = false;
                  networking.networkmanager.enable = true;
                  environment.systemPackages = [
                    pkgs.rsync
                    pkgs.git
                    pkgs.nvme-cli
                    pkgs.util-linux
                  ];
                  users.users.root.password = nixpkgs.lib.mkForce "54321";
                  users.users.root.initialHashedPassword = nixpkgs.lib.mkForce null;
                  users.users.root.openssh.authorizedKeys.keys = [ publicKeys.lennart ];
                  boot.kernelPackages = pkgs.linuxPackages_6_18;
                  boot.supportedFilesystems.bcachefs = nixpkgs.lib.mkForce true;
                  boot.supportedFilesystems.zfs = nixpkgs.lib.mkForce false;
                }
              )
            ];
          };
        };

      packages.x86_64-linux = {
        # Helper scripts
        gen-host-keys = pkgs.callPackage ./scripts/gen-host-keys.nix { };
        gen-wireguard-keys = pkgs.callPackage ./scripts/gen-wireguard-keys.nix { };
        terraform = pkgs.callPackage ./scripts/terraform.nix { };
        sync-restic-secrets = pkgs.callPackage ./scripts/sync-restic-secrets.nix { };
        gen-vpn-mail-secrets = pkgs.callPackage ./scripts/gen-vpn-mail-secrets.nix { };
        gen-mail-dkim-keys = pkgs.callPackage ./scripts/gen-mail-dkim-keys.nix { };
        gen-mail-account = pkgs.callPackage ./scripts/gen-mail-account.nix { };
        deploy-hosts = pkgs.callPackage ./scripts/deploy-hosts.nix { };
        fast-deploy = pkgs.callPackage ./scripts/fast-deploy.nix { };
        setup-host = pkgs.callPackage ./scripts/setup-host.nix { };
        add-antibuilding-peer = pkgs.callPackage ./scripts/add-antibuilding-peer.nix { };
        add-dn42-peer = pkgs.callPackage ./scripts/add-dn42-peer.nix { };
        add-workstation = pkgs.callPackage ./scripts/add-workstation.nix { };

        generate-docs = pkgs.callPackage ./scripts/generate-docs.nix { };
        generate-installer = pkgs.callPackage ./scripts/generate-installer.nix { };
        generate-raspi-image = pkgs.callPackage ./scripts/generate-raspi-image.nix { };

        # Its authorize command makes the credentials for it.
        inherit (pkgs) gmail-send;
      };

      checks.x86_64-linux = {
        gmail-send = pkgs.gmail-send.tests.cargo;
        gmail-send-nixos = pkgs.testers.runNixOSTest (import ./modules/services/mail/gmail-send/test.nix stalwart-module);
      };

      formatter.x86_64-linux = pkgs.nixpkgs-fmt;
    };
}
