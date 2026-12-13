# What the container can reach, and what can reach it. Each container gets its
# own network unit: it creates the container's user and network namespaces and
# connects them with pasta. pasta turns the guest's TCP and UDP into ordinary
# sockets of its own, so the host kernel never routes or NATs the guest's
# packets, and they leave from the host's addresses. pasta may only open
# connections to the container's `outgoingTcpPorts` and `outgoingUdpPorts`, on
# the host itself and other containers (local), private, link-local and VPN
# ranges (internal) or public addresses (global). The host forwards the
# container's `tcpPorts` and `udpPorts` on loopback, or with mode global on all
# of its addresses, for each of the port's IP versions, and nothing else. With
# `dns`, the guest's DNS goes to its gateway, which pasta forwards to the host's
# resolver, so names resolve as on the host, dn42's too, and DNS blocklists see
# the host's address instead of a public resolver's.
{ config, lib, pkgs, ... }:
let
  cfg = config.isocon;
  inherit (import ./names.nix { inherit lib; }) unit networkUnit networkDir holder uidBase units networkUnits;

  # pdns-recursor (../../common/dns-resolver.nix).
  hostResolver = "127.0.0.2";

  # pasta runs unprivileged in the container's user namespace, so it can't bind
  # ports below 1024. It listens on 30000 + port for them instead, and the
  # nftables rules below redirect the port there. Ranges start from 1024 up.
  pastaPort = port: if lib.isInt port && port < 1024 then 30000 + port else port;

  # The ports of a port or a range like "49000-50000", which pasta forwards
  # with a single rule.
  portsOf = port: if lib.isInt port then [ port ] else
  let bounds = map lib.toInt (lib.splitString "-" port); in lib.range (lib.head bounds) (lib.last bounds);

  listenAddresses = { mode, ipv4, ipv6, ... }:
    lib.optional ipv4 ({ local = "127.0.0.1"; global = "0.0.0.0"; }.${mode})
    ++ lib.optional ipv6 ({ local = "::1"; global = "::"; }.${mode});

  # pasta's options for the container's ports of one protocol. Without any,
  # pasta would forward every port the guest listens on.
  forwardedPorts = protocol: ports:
    let specs = lib.concatMap (p: map (address: "${address}/${toString (pastaPort p.port)}:${toString p.port}") (listenAddresses p)) ports;
    in lib.concatMapStringsSep " " (spec: "--${protocol}-ports ${spec}") (if specs == [ ] then [ "none" ] else specs);

  # The ports below 1024 of all containers, with their protocol.
  lowPorts = lib.filter ({ port, ... }: lib.isInt port && port < 1024) (lib.concatMap
    (container: map (p: p // { protocol = "tcp"; }) container.tcpPorts ++ map (p: p // { protocol = "udp"; }) container.udpPorts)
    (builtins.attrValues cfg));
  globalLowPorts = lib.filter ({ mode, ... }: mode == "global") lowPorts;
  redirects = match: lib.concatMapStrings ({ protocol, port, ... }: "${match} ${protocol} dport ${toString port} dnat to :${toString (pastaPort port)}\n");

  # The ports that each container may connect to on local, internal or global
  # addresses, as UID . protocol . port.
  outgoing = kind: lib.concatLists (lib.mapAttrsToList
    (name: container:
      let entries = protocol: ports: map ({ port, ... }: "${toString (uidBase name)} . ${protocol} . ${toString port}") (lib.filter (p: p.${kind}) ports);
      in entries "tcp" container.outgoingTcpPorts ++ entries "udp" container.outgoingUdpPorts)
    cfg);
  elements = list: lib.optionalString (list != [ ]) "elements = { ${lib.concatStringsSep ", " list} }";

  passt = pkgs.callPackage ./passt.nix { };

  # The namespaces belong to the container's host user, so that pasta and
  # runsc, as that user, can join them. A sleeping holder keeps them alive and
  # reports its PID once they exist; runsc finds them through ${holder name}.
  # pasta forks into the background once the network is up. All port
  # forwarding defaults to "auto", so each direction is set explicitly. ICMP
  # stays on, as without it pasta also ignores NDP, which the guest needs to
  # reach its IPv6 gateway. The guest's sockets are in gVisor, not in the
  # namespace's kernel, so pasta must deliver connections over the tap device
  # instead of splicing them to the namespace's loopback.
  setupNetwork = name: container: pkgs.writeShellScript "${networkUnit name}" ''
    set -eu
    exec 3< <(${pkgs.util-linux}/bin/unshare --user --net -- \
      ${pkgs.bash}/bin/sh -c 'echo $$; exec ${pkgs.coreutils}/bin/sleep infinity')
    read -r pid <&3
    ${pkgs.coreutils}/bin/ln -sfn /proc/$pid ${holder name}
    exec ${passt}/bin/pasta --quiet --pid /run/${networkDir name}/pasta.pid \
      --userns /proc/$pid/ns/user --netns /proc/$pid/ns/net \
      --config-net --ns-ifname eth0 \
      --address ${container.address4} --netmask 24 --gateway ${container.gateway4} \
      --address ${container.address6} --gateway ${container.gateway6} --no-map-gw \
      ${lib.optionalString container.dns "--dns-forward ${container.gateway4} --dns-host ${hostResolver}"} \
      --no-dhcp --no-dhcpv6 --no-ra --no-splice \
      ${forwardedPorts "tcp" container.tcpPorts} ${forwardedPorts "udp" container.udpPorts} \
      --tcp-ns none --udp-ns none
  '';

  # Makes the container's IDs those of uidBase (./names.nix). Mapping more than
  # one's own ID takes root.
  mapIds = name: pkgs.writeShellScript "${networkUnit name}-ids" ''
    set -eu
    echo "0 ${toString (uidBase name)} 65536" > ${holder name}/uid_map
    echo "0 ${toString (uidBase name)} 65536" > ${holder name}/gid_map
  '';
in
{
  config = lib.mkIf (cfg != { }) {
    assertions = [
      {
        assertion = lib.allUnique (lib.concatMap (container: lib.concatMap ({ port, ... }: map pastaPort (portsOf port)) container.tcpPorts) (builtins.attrValues cfg));
        message = "isocon: the same TCP port is forwarded twice (ports below 1024 also take 30000 + port).";
      }
      {
        assertion = lib.allUnique (lib.concatMap (container: lib.concatMap ({ port, ... }: map pastaPort (portsOf port)) container.udpPorts) (builtins.attrValues cfg));
        message = "isocon: the same UDP port is forwarded twice (ports below 1024 also take 30000 + port).";
      }
      {
        assertion = lib.all ({ ipv4, ipv6, ... }: ipv4 || ipv6) (lib.concatMap (container: container.tcpPorts ++ container.udpPorts) (builtins.attrValues cfg));
        message = "isocon: a forwarded port has neither ipv4 nor ipv6.";
      }
      {
        assertion = lib.all ({ port, ... }: lib.isInt port || lib.head (portsOf port) >= 1024) (lib.concatMap (container: container.tcpPorts ++ container.udpPorts) (builtins.attrValues cfg));
        message = "isocon: a forwarded port range starts below 1024.";
      }
      {
        assertion = lib.all ({ local, internal, global, ... }: local || internal || global) (lib.concatMap (container: container.outgoingTcpPorts ++ container.outgoingUdpPorts) (builtins.attrValues cfg));
        message = "isocon: an outgoing port has neither local, internal nor global.";
      }
      {
        # Without nftables, the rules below silently do nothing.
        assertion = config.networking.nftables.enable;
        message = "isocon needs networking.nftables.enable.";
      }
    ];

    systemd.services = lib.mkMerge [
      (units cfg (name: _: {
        bindsTo = [ "${networkUnit name}.service" ];
        after = [ "${networkUnit name}.service" ];
        # Keeps runsc itself off the host's network; the sandbox joins the
        # container's network namespace.
        serviceConfig.PrivateNetwork = true;
      }))

      (networkUnits cfg (name: container: {
        description = "Namespaces and network of isolated container ${name}";
        # Stops and restarts with the container, for fresh namespaces.
        partOf = [ "${unit name}.service" ];
        serviceConfig = {
          Type = "forking";
          PIDFile = "/run/${networkDir name}/pasta.pid";
          ExecStart = setupNetwork name container;
          ExecStartPost = "+${mapIds name}";
          RuntimeDirectory = networkDir name;
        };
      }))
    ];

    networking.nftables.tables.isocon = {
      family = "inet";
      content = ''
        set private4 {
          type ipv4_addr
          flags interval
          elements = { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12,
                       192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 }
        }

        set private6 {
          type ipv6_addr
          flags interval
          elements = { ::/127, 64:ff9b:1::/48, 100::/64, 2001::/23, 2002::/16, fc00::/7, fe80::/10, ff00::/8 }
        }

        # The containers' host users, by UID: NixOS checks the rules at build
        # time, where user names don't resolve.
        set containers {
          typeof meta skuid
          elements = { ${lib.concatMapStringsSep ", " (name: toString (uidBase name)) (builtins.attrNames cfg)} }
        }

        # Those with dns.
        set dns {
          typeof meta skuid
          ${elements (map (name: toString (uidBase name)) (builtins.attrNames (lib.filterAttrs (_: container: container.dns) cfg)))}
        }

        set outgoing-local {
          typeof meta skuid . meta l4proto . ct original proto-dst
          flags interval
          ${elements (outgoing "local")}
        }

        set outgoing-internal {
          typeof meta skuid . meta l4proto . ct original proto-dst
          flags interval
          ${elements (outgoing "internal")}
        }

        set outgoing-global {
          typeof meta skuid . meta l4proto . ct original proto-dst
          flags interval
          ${elements (outgoing "global")}
        }

        chain output {
          # pasta connects from the host itself, where the NixOS firewall would
          # let it reach e.g. ssh. Replies to connections from the host (nginx)
          # are fine. The port is the one the guest connected to: redirect-out
          # has already changed it for other containers' ports below 1024.
          type filter hook output priority filter; policy accept;
          meta skuid @containers ct state established,related accept
          meta skuid @dns ip daddr ${hostResolver} meta l4proto { tcp, udp } th dport 53 accept
          meta skuid . meta l4proto . ct original proto-dst @outgoing-local fib daddr type local accept
          meta skuid @containers fib daddr type local drop
          meta skuid . meta l4proto . ct original proto-dst @outgoing-internal ip daddr @private4 accept
          meta skuid . meta l4proto . ct original proto-dst @outgoing-internal ip6 daddr @private6 accept
          meta skuid @containers ip daddr @private4 drop
          meta skuid @containers ip6 daddr @private6 drop
          meta skuid . meta l4proto . ct original proto-dst @outgoing-global accept
          meta skuid @containers drop
        }

        # Ports below 1024 to pasta's ports for them: global ones from other
        # machines, and all from the host itself. Only the port changes, so
        # pasta's addresses decide who gets through, as for the other ports. Of
        # 127.0.0.0/8, only pasta's 127.0.0.1 leads to the containers; the rest
        # stays the host's, like systemd-resolved's 127.0.0.53:53.
        chain redirect-in {
          type nat hook prerouting priority dstnat; policy accept;
          ${redirects "fib daddr type local" globalLowPorts}
        }

        chain redirect-out {
          type nat hook output priority dstnat; policy accept;
          ${redirects "fib daddr type local ip daddr != 127.0.0.0/8" lowPorts}
          ${redirects "ip daddr 127.0.0.1" lowPorts}
          ${redirects "meta nfproto ipv6 fib daddr type local" lowPorts}
        }
      '';
    };
  };
}
