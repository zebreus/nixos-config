# The homepage of the antibuilding: one static page, whose directory of rooms
# lists the machines of the mesh. It is at the main domain and, in dn42, at
# antibuilding.dn42, without TLS, as no public CA signs dn42 names.
{ config, lib, pkgs, ... }:
let
  rooms = lib.concatMapStrings
    (machine: ''
      <tr><td>No. ${toString machine.address}</td><td>${machine.name}</td><td>${machine.antibuildingIp6}</td></tr>
    '')
    (lib.sort (a: b: a.address < b.address) (lib.attrValues config.meta.machines));
  site = {
    root = pkgs.writeTextDir "index.html" (lib.replaceStrings [ "@rooms@" ] [ rooms ] (builtins.readFile ./index.html));
    locations."/fonts/".alias = "${pkgs.courier-prime}/share/fonts/truetype/";
  };
in
{
  imports = [ ./dns.nix ];

  config = lib.mkIf config.meta.self.homepage.enable {
    services.nginx = {
      enable = true;
      virtualHosts.${config.meta.domain} = site // {
        enableACME = true;
        forceSSL = true;
      };
      virtualHosts."antibuilding.dn42" = site;
    };
  };
}
