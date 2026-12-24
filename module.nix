{ config, lib, pkgs, ... }:
let
  apps = import ./apps.nix pkgs;

  mkService = name: app: lib.nameValuePair "myapps-${name}" {
    wantedBy = [ "myapps.target" ];
    partOf = [ "myapps.target" ]; # restarting the target restarts this
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    path = [ pkgs.git ] ++ (app.packages or [ ]);
    environment.HOME = "/var/lib/myapps-${name}";
    startLimitIntervalSec = 0; # keep retrying, like pm2

    preStart = ''
      cd "$HOME"
      [ -d src/.git ] || git init -q src
      cd src
      git remote remove origin 2>/dev/null || true
      git remote add origin ${lib.escapeShellArg app.repo}
      if git fetch --depth 1 origin ${lib.escapeShellArg (app.ref or "HEAD")}; then
        git reset --hard FETCH_HEAD
      else
        echo "fetch failed, using the existing checkout"
        git rev-parse --verify HEAD
      fi
      ${app.build or ""}
    '';

    script = ''
      cd "$HOME/src"
      ${app.run}
    '';

    serviceConfig = {
      DynamicUser = true;
      StateDirectory = "myapps-${name}";
      Restart = "always";
      RestartSec = 10;
      TimeoutStartSec = "15min";
    } // lib.optionalAttrs (app ? envFile) {
      EnvironmentFile = app.envFile;
    };
  };
in
{
  systemd.services = lib.mapAttrs' mkService apps;

  systemd.targets.myapps.wantedBy = [ "multi-user.target" ];

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "myapps-update" ''
      set -e
      sudo nixos-rebuild switch --option tarball-ttl 0
      sudo systemctl restart myapps.target
    '')
    pkgs.systemctl-tui
  ];

  # Web dashboard on port 9090 (not opened in the firewall)
  services.cockpit.enable = true;
}
