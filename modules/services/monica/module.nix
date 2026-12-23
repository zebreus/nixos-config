# nixpkgs' Monica module, without its `artisan key:generate --force`. That
# replaces the key from appKeyFile with a random one on every start, which
# logs everyone out and makes the secrets Monica encrypted with the old key,
# like those of two-factor logins, unreadable.
{ lib, modulesPath, ... }:
let
  module = builtins.replaceStrings
    [ "          \${php} artisan key:generate --force\n" "../web-servers/" ]
    [ "" "${modulesPath}/services/web-servers/" ]
    (builtins.readFile "${modulesPath}/services/web-apps/monica.nix");
in
{
  disabledModules = [ "services/web-apps/monica.nix" ];
  imports = [ (assert !lib.hasInfix "key:generate" module; builtins.toFile "monica.nix" module) ];
}
