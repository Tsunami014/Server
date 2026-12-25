{ config, lib, pkgs, ... }:
let
  apps = import ./apps.nix pkgs;

  # A safe credential name for each destination path
  secretId = dest: builtins.hashString "sha256" dest;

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
      ${lib.concatMapStrings (dest: ''
        install -D -m 600 "$CREDENTIALS_DIRECTORY/${secretId dest}" ${lib.escapeShellArg dest}
      '') (builtins.attrNames (app.secrets or { }))}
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
      LoadCredential = lib.mapAttrsToList
        (dest: source: "${secretId dest}:${source}")
        (app.secrets or { });
    } // lib.optionalAttrs (app ? envFile) {
      EnvironmentFile = app.envFile;
    };
  };
in
{
  options.myapps.dashboardHost = lib.mkOption {
    type = lib.types.str;
    example = "192.168.1.50";
    description = "IP address or domain you type to reach the dashboard.";
  };

  config = {
    systemd.services = lib.mapAttrs' mkService apps;

    systemd.targets.myapps.wantedBy = [ "multi-user.target" ];

    environment.systemPackages = [
      (pkgs.writeShellScriptBin "upd-myapps" ''
        set -e
        sudo nixos-rebuild switch --option tarball-ttl 0
        sudo systemctl restart myapps.target
      '')
      pkgs.systemctl-tui
    ];

    # Web dashboard
    services.cockpit = {
      enable = true;
      openFirewall = true;
      allowed-origins = [
        "https://${config.myapps.dashboardHost}:${toString config.services.cockpit.port}"
      ];
    };

    programs.bash.interactiveShellInit = ''
      echo "Dashboard: https://${config.myapps.dashboardHost}:${toString config.services.cockpit.port}"
    '';
  };
}
