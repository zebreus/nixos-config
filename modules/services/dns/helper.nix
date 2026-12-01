{ lib }: rec {
  # splitStringIntoChunks = str -> int -> [str]
  splitStringIntoChunks = str: maxLength:
    let
      numberOfChunks = 1 + (((builtins.stringLength str) - 1) / maxLength);
    in
    builtins.map (i: builtins.substring (i * maxLength) maxLength str) (lib.range 0 (numberOfChunks - 1));

  # Quote a string and split it into chunks for a TXT record
  # quoteTxtEntry = str -> str
  quoteTxtEntry = str:
    let
      chunks = splitStringIntoChunks str 250;
    in
    builtins.concatStringsSep " " (builtins.map (s: "\"" + s + "\"") chunks);

  # The SOA and NS records of a zone of ours, and the A and AAAA records of
  # the nameservers inside it.
  # zoneContent = str -> [{ name, ip4, ip6, primary }] -> definition
  zoneContent = zone: nameservers: lib.mkMerge ([
    (lib.mkBefore ''
      $TTL 60
      $ORIGIN ${zone}.
      @ SOA ${(lib.findSingle (nameserver: nameserver.primary) null null nameservers).name}. lennart.zebre.us. 0 14400 3600 604800 300
    '')
    ''
      ; TXT for keyoxide
      @ IN TXT ${quoteTxtEntry "openpgp4fpr:2D53CFEA1AB4017BB327AFE310A46CC3152D49C5"}
    ''
  ]
  ++
  # Nameservers
  (lib.map
    (nameserver: "@ NS ${nameserver.name}.")
    nameservers)
  ++
  # A and AAAA entries for the nameservers, if this is the main domain
  (lib.concatMap
    (nameserver:
      (if nameserver.ip4 != null then [ "${lib.removeSuffix ".${zone}" nameserver.name} A ${nameserver.ip4}" ] else [ ])
        ++
        (if nameserver.ip6 != null then [ "${lib.removeSuffix ".${zone}" nameserver.name} AAAA ${nameserver.ip6}" ] else [ ])
    )
    (lib.filter (nameserver: lib.hasSuffix ".${zone}" nameserver.name) nameservers)
  ));
}
