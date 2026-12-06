# The homepage of the antibuilding: one static page, whose directory of rooms
# lists the machines of the mesh.
{ config, lib, pkgs, ... }:
let
  rooms = lib.concatMapStrings
    (machine: ''
      <li><span class="plate">No. ${toString machine.address}</span><b>${machine.name}</b><code>${machine.antibuildingIp6}</code></li>
    '')
    (lib.sort (a: b: a.address < b.address) (lib.attrValues config.meta.machines));
in
{
  imports = [ ./dns.nix ];

  config = lib.mkIf config.meta.self.homepage.enable {
    services.nginx = {
      enable = true;
      virtualHosts.${config.meta.domain} = {
        enableACME = true;
        forceSSL = true;
        root = pkgs.writeTextDir "index.html" (lib.replaceStrings [ "@rooms@" ] [ rooms ] (builtins.readFile ./index.html));
        locations."/fonts/".alias = "${pkgs.courier-prime}/share/fonts/truetype/";
      };
    };
  };
}
