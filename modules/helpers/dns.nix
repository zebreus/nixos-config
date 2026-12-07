{ lib }:
{
  # Quote a string and split it into chunks for a TXT record.
  # quoteTxtEntry = str -> str
  quoteTxtEntry = str:
    let
      chunks = builtins.map
        (i: builtins.substring (i * 250) 250 str)
        (lib.range 0 ((builtins.stringLength str - 1) / 250));
    in
    builtins.concatStringsSep " " (builtins.map (s: "\"${s}\"") chunks);
}
