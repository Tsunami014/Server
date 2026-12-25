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
  names = toString (builtins.attrNames apps);

  myapps = pkgs.writeShellScriptBin "myapps" ''
    usage() { echo "usage: myapps [logs NAME | restart NAME]"; exit 1; }
    get() { systemctl show "myapps-$1" -p "$2" --value; }
    num() { case "$1" in ""|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

    case "''${1:-}" in
      "")
        declare -A before
        for n in ${names}; do before[$n]=$(num "$(get $n CPUUsageNSec)"); done
        sleep 1
        printf '%-16s %-10s %6s %8s %9s\n' APP STATE CPU MEMORY RESTARTS
        for n in ${names}; do
          cpu=$(( ($(num "$(get $n CPUUsageNSec)") - ''${before[$n]}) / 10000000 ))
          mem=$(( $(num "$(get $n MemoryCurrent)") / 1048576 ))
          printf '%-16s %-10s %5s%% %6sMB %9s\n' $n "$(get $n ActiveState)" $cpu $mem "$(get $n NRestarts)"
        done ;;
      logs) [ -n "''${2:-}" ] || usage; journalctl -u "myapps-$2" -n 100 -f ;;
      restart) [ -n "''${2:-}" ] || usage; sudo systemctl restart "myapps-$2" ;;
      *) usage ;;
    esac
  '';
in
{
  systemd.services = lib.mapAttrs' mkService apps;

  systemd.targets.myapps.wantedBy = [ "multi-user.target" ];

  environment.systemPackages = [
    myapps
    (pkgs.writeShellScriptBin "myapps-upd" ''
      set -e
      sudo nixos-rebuild switch --option tarball-ttl 0
      sudo systemctl restart myapps.target
    '')
  ];

  programs.bash.interactiveShellInit = ''
    echo "Apps: 'myapps' for status, 'myapps logs NAME', 'myapps restart NAME', 'myapps-upd' to update"
  '';
}
