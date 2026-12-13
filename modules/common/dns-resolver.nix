{ config, ... }: {

  services.resolved = {
    enable = true;

    settings.Resolve = {
      DNS = "127.0.0.2";
      DNSStubListener = true;
    };
  };
  networking.resolvconf.useLocalResolver = true;

  services.pdns-recursor = {
    enable = true;
    dns = {
      # For resolved, and for isocon's containers, whose DNS pasta forwards
      # here (../helpers/isocon/network.nix). pasta only forwards to port 53,
      # which isocon redirects to containers on 127.0.0.1 and ::1, and which
      # resolved has on 127.0.0.53.
      address = [ "127.0.0.2" ];
      allowFrom = [ "127.0.0.0/8" ];
    };
    settings = {
      outgoing.source_address = [
        "::"
        "0.0.0.0"
      ];
      recursor.server_id = config.networking.hostName;
      # loglevel = "7";
      # trace = "yes";
    };
    luaConfig = ''
      zoneToCache(".", "url", "https://www.internic.net/domain/root.zone", { refreshPeriod = 0 })
    '';
  };
}
