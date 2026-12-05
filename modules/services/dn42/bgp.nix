# The bird configuration of the BGP speaker in ./guest.nix: the filters of the
# sessions with the other networks, the ROA tables and our own network.
{ ipv4Prefix, ipv6Prefix, routerId }: ''
  define OWNAS = 4242421403;
  define OWNNET = ${ipv4Prefix}.128/27;
  define OWNNETv6 = ${ipv6Prefix}::/48;
  define OWNNETSET = [ ${ipv4Prefix}.128/27 ];
  define OWNNETSETv6 = [ ${ipv6Prefix}::/48 ];

  router id ${routerId};

  ipv4 table bgp4;
  ipv6 table bgp6;
  roa4 table dn42_roa;
  roa6 table dn42_roa_v6;

  protocol device {}

  function is_self_net() -> bool {
    return net ~ OWNNETSET;
  }

  function is_self_net_v6() -> bool {
    return net ~ OWNNETSETv6;
  }

  function is_valid_network() -> bool {
    return net ~ [
      172.20.0.0/14{21,29}, # dn42
      172.20.0.0/24{28,32}, # dn42 Anycast
      172.21.0.0/24{28,32}, # dn42 Anycast
      172.22.0.0/24{28,32}, # dn42 Anycast
      172.23.0.0/24{28,32}, # dn42 Anycast
      172.31.0.0/16+,       # ChaosVPN
      10.100.0.0/14+,       # ChaosVPN
      10.127.0.0/16{16,32}, # neonetwork
      10.0.0.0/8{15,24}     # Freifunk.net
    ];
  }

  function is_valid_network_v6() -> bool {
    return net ~ [
      fd00::/8{44,64} # ULA address space as per RFC 4193
    ];
  }

  filter dn42_import_v4 {
    if is_valid_network() && !is_self_net() && roa_check(dn42_roa, net, bgp_path.last) = ROA_VALID then accept;
    reject;
  };

  function dn42_export_v4(ip next_hop) {
    if !is_valid_network() || source !~ [RTS_STATIC, RTS_BGP] then reject;
    bgp_next_hop = next_hop;
    accept;
  }

  filter dn42_import_v6 {
    if is_valid_network_v6() && !is_self_net_v6() && roa_check(dn42_roa_v6, net, bgp_path.last) = ROA_VALID then accept;
    reject;
  };

  function dn42_export_v6(ip next_hop) {
    if !is_valid_network_v6() || source !~ [RTS_STATIC, RTS_BGP] then reject;
    bgp_next_hop = next_hop;
    accept;
  }

  protocol static {
      roa4 { table dn42_roa; };
      include "/etc/bird/roa_dn42.conf";
  };

  protocol static {
      roa6 { table dn42_roa_v6; };
      include "/etc/bird/roa_dn42_v6.conf";
  };

  # Our own network goes to the peers.
  protocol static {
      route OWNNET unreachable;

      ipv4 {
          table bgp4;
          import all;
          export none;
      };
  }

  protocol static {
      route OWNNETv6 unreachable;

      ipv6 {
          table bgp6;
          import all;
          export none;
      };
  }

  template bgp dnpeers {
      local as OWNAS;

      enable extended messages on;
      graceful restart on;
      long lived graceful restart on;
  }
''
