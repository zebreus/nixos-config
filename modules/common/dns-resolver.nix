{ config, ... }: {

  services.resolved = {
    enable = true;

    settings.Resolve = {
      DNS = "[::1]:54";
      DNSStubListener = true;
      FallbackDns = [
        "9.9.9.9"
        "1.1.1.1"
      ];
    };
  };
  networking.resolvconf.useLocalResolver = true;

  services.pdns-recursor = {
    enable = true;
    dns = {
      port = 54;
      allowFrom = [
        "127.0.0.0/8"
        "::1/128"
      ];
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
