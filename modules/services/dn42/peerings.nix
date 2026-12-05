# The dn42 peerings of the router (meta.services.dn42). Only the enabled ones
# get BGP sessions. Peerings with neighbors are on the CCCB exchange
# (./cccb.nix) and outside dn42: we only take their prefixes listed by origin
# AS, and only give them our own network. The others get a tunnel and a
# <name>.dn42 DNS name, with the preshared key in the secret <name>_psk_dn42
# if presharedKey is set. The attribute names only use lowercase letters,
# numbers and underscores, as they name interfaces and bird protocols.
{
  echonet = {
    # Waiting for new peering data from the peer.
    enable = false;
    peerLinkLocal = "fe80::715";
    ownLinkLocal = "fe80::1234:5678";
    asNumber = "4242420714";
    publicWireguardEndpoint = "opportunity.echonet.red:1403";
    publicWireguardKey = "UrANRZ2S0WzUbo3cCIbT0PP/VAucFFeGLNP3aY/ovyM=";
    publicWireguardPort = "5";
  };
  adhd = {
    # Waiting for new peering data from the peer.
    enable = false;
    peerLinkLocal = "fe80::497a";
    ownLinkLocal = "fe80::6970:7636";
    asNumber = "4242420575";
    # publicWireguardEndpoint = "de01.dn42.lare.cc:21403";
    publicWireguardKey = "9TIP7eWcgoCKMBcnMzXS+KfDeoyB0TnVssAK+xYeZjA=";
    publicWireguardPort = "3";
  };
  kioubit_de2 = {
    enable = true;
    peerLinkLocal = "fe80::ade0";
    ownLinkLocal = "fe80::1920:4444";
    asNumber = "4242423914";
    publicWireguardEndpoint = "de2.g-load.eu:21403";
    publicWireguardKey = "B1xSG/XTJRLd+GrWDsB06BqnIq8Xud93YVh/LYYYtUY=";
  };
  larede01 = {
    enable = true;
    peerLinkLocal = "fe80::3035:130";
    ownLinkLocal = "fe80::4249:7543";
    asNumber = "4242423035";
    publicWireguardEndpoint = "de01.dn42.lare.cc:21403";
    publicWireguardKey = "OL2LE2feDsFV+fOC4vo4u/1enuxf3m2kydwGRE2rKVs=";
    publicWireguardPort = "4";
  };
  routedbits_de1 = {
    enable = true;
    peerLinkLocal = "fe80::207";
    ownLinkLocal = "fe80::1920:3289";
    asNumber = "4242420207";
    publicWireguardEndpoint = "router.fra1.routedbits.com:51403";
    publicWireguardKey = "FIk95vqIJxf2ZH750lsV1EybfeC9+V8Bnhn8YWPy/l8=";
    publicWireguardPort = "57319";
    presharedKey = true;
  };
  pogopeering = {
    enable = false;
    peerLinkLocal = "fe80::1312";
    ownLinkLocal = "fe80::acab";
    asNumber = "4242420663";
    publicWireguardEndpoint = "de01.dn42.lare.cc:21403";
    publicWireguardKey = "NxHkdwZPVL+3HdrHTFOslUpUckTf0dzEG9qpZ0FTBnA=";
    publicWireguardPort = "1";
  };
  # Not reachable in dn42: the route collector had no route through
  # AS4242420611 on any day checked from January 2024 to December 2026, also
  # not right after we peered in June 2024. It is still registered.
  sebastians = {
    enable = false;
    peerLinkLocal = "fe80::cafe";
    ownLinkLocal = "fe80::beef";
    asNumber = "4242420611";
    publicWireguardEndpoint = "pioneer.sebastians.dev:51822";
    publicWireguardKey = "saICY1kV8JbuPOQNQLtm9TnVP2CuxC0qFSkd69pEKQQ=";
    publicWireguardPort = "2";
  };
  # The route server of the CCCB exchange. It only has us on IPv4.
  cccb_rs = {
    enable = true;
    asNumber = "64999";
    neighbors = [ "10.55.0.251" ];
    prefixes = { };
  };

  # aprl on the CCCB exchange, directly, as the route server doesn't carry
  # IPv6 for us.
  aprl = {
    enable = true;
    asNumber = "208709";
    neighbors = [ "10.55.0.13" "2001:db8:55::13" ];
    # Her route6 objects in the RIPE database.
    prefixes."208709" = [
      "2a0e:8f02:2031::/48"
      "2a0e:8f02:2032::/48"
      "2a0e:8f02:2038::/48"
      "2a0e:8f02:2039::/48"
    ];
  };
  lgcl = {
    # lgcl doesn't negotiate extended next hop, and its tunnel has no IPv4
    # address, so no IPv4 route can cross it. Disabled until that changes.
    enable = false;
    peerLinkLocal = "fe80::4d:6172:6379";
    ownLinkLocal = "fe80::1234:9320";
    asNumber = "4242421825";

    publicWireguardKey = "5EW7R+x2LUsfKT8kf9mh2cvaEM/J9TB8LTEOI6GsQgg=";
    publicWireguardPort = "10933";
    # My public key: jW8LkLPgcCM16I1fUfWrkjP9nP7XguOkjsslPWts2BQ=
    # My endpoint: lgcl.dn42.antibuild.ing:10933
    # My AS: 4242421403
  };
  ellie = {
    enable = false;
    peerLinkLocal = "fe80::8943:2034:2342";
    ownLinkLocal = "fe80::1234:9320";
    asNumber = "4242421111";

    publicWireguardKey = "/68diNYU0Lsa+gQ/FS8uaRoU0eYICc/xvaLo7yFSgCA=";
    publicWireguardPort = "17230";
    # My public key: l0Vzs8CKYTJooVtkKJlS7WRtSN9umo9EHodv9FnCCko=
    # My endpoint: ellie.dn42.antibuild.ing:17230
    # My AS: 4242421403
  };
  tech9_de02 = {
    enable = true;
    peerLinkLocal = "fe80::1588";
    ownLinkLocal = "fe80::100";
    asNumber = "4242421588";
    publicWireguardEndpoint = "de-fra02.dn42.tech9.io:57226";
    publicWireguardKey = "MD1EdVe9a0yycUdXCH3A61s3HhlDn17m5d07e4H33S0=";
    publicWireguardPort = "12913";
    # Peering 4003 in tech9's self-service (ssh cli@cli.dn42.tech9.io), with
    # our endpoint kashenblade.outside.antibuild.ing:12913.
  };
  stephanj = {
    # Waiting for new peering data from the peer.
    enable = false;
    peerLinkLocal = "fe80::8943:2034:2342";
    ownLinkLocal = "fe80::1234:9320";
    asNumber = "64674";

    publicWireguardEndpoint = "proxyvm.stejau.de:56415";
    publicWireguardKey = "N2GzXIVIxHTZpyPOkw1D8DX6Hyo6YWQOdMXJ2DswgW0=";
    publicWireguardPort = "15133";
    # My public key: vZyOA4Kj+Si9OmakDnEKiS1kWYmjkkui4jdeI+iraSg=
    # My endpoint: stephanj.dn42.antibuild.ing:15133
    # My AS: 4242421403
    #
    # !!! Make sure to restart the other sides wireguard AFTER we deployed our DNS config
  };
  decade = {
    enable = true;
    peerLinkLocal = "fe80::706c:6569:6164:6573";
    ownLinkLocal = "fe80::1234:9320";
    asNumber = "4242420069";

    publicWireguardKey = "IRkZN2ZvfDBG/EZwH1ak/8047mIK4FPgke53cOibDkw=";
    publicWireguardPort = "5241";
    # My public key: 7lS7x+2NVx7FQgdN6qpioF8nJn95mBkctv3Gg4h/lDA=
    # My endpoint: decade.dn42.antibuild.ing:5241
    # My AS: 4242421403
    #
    # !!! Make sure to restart the other sides wireguard AFTER we deployed our DNS config
  };
  zaphyra = {
    enable = true;
    peerLinkLocal = "fe80::6b61";
    ownLinkLocal = "fe80::1234:9320";
    asNumber = "4242421718";
    publicWireguardEndpoint = "router-a.dn42.zaphyra.eu:51827";
    publicWireguardKey = "3CB+RLYUkaoaLctU0KLKtCsWacUkNJ0o5FcXfbdLbU0=";
    publicWireguardPort = "15569";
    # My public key: vambITMGGpA7kxCRGFlY1X36bevxXYELT/ORNgZ72ms=
    # My endpoint: zaphyra.dn42.antibuild.ing:15569
    # My AS: 4242421403
    #
    # !!! Make sure to restart the other sides wireguard AFTER we deployed our DNS config
  };
  # MARKER_PEERING_CONFIGURATIONS
  # example = {
  #   enable = true;
  #   peerLinkLocal = "fe80";
  #   ownLinkLocal = "fe80";
  #   asNumber = "12345";
  #   # publicWireguardEndpoint = "de01.dn42.lare.cc:21403";
  #   publicWireguardKey = "xxxxx";
  #   publicWireguardPort = "5";
  # };
}
