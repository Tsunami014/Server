{ config, lib, pkgs, ... }:
let
  apps = import ./apps.nix pkgs;
  home = "/var/lib/myapps";
  secretId = app: dest: builtins.hashString "sha256" "${app}/${dest}";

  launcher = name: app: pkgs.writeShellScript "myapps-${name}" ''
    set -eo pipefail
    echo "=== NEW RUN ==="
    export PATH=${lib.makeBinPath ([ pkgs.git pkgs.coreutils pkgs.bash ] ++ (app.packages or [ ]))}:$PATH

    mkdir -p ${home}/${name}
    cd ${home}/${name}
    ${lib.optionalString (app ? repo) ''
      [ -d .git ] || git init -q
      git remote remove origin 2>/dev/null || true
      git remote add origin ${lib.escapeShellArg app.repo}
      if git fetch -q --depth 1 origin ${lib.escapeShellArg (app.ref or "HEAD")}; then
        git reset -q --hard FETCH_HEAD
      else
        echo "fetch failed, using the existing checkout"
        git rev-parse --verify HEAD
      fi
    ''}

    ${lib.concatMapStrings (dest: ''
      install -D -m 600 "$CREDENTIALS_DIRECTORY/${secretId name dest}" ${lib.escapeShellArg dest}
    '') (builtins.attrNames (app.secrets or { }))}
    ${lib.optionalString (app ? envFile) ''
      set -a
      . "$CREDENTIALS_DIRECTORY/${secretId name "env"}"
      set +a
    ''}
    ${app.build or ""}
    ${lib.optionalString (!lib.hasInfix "\n" app.run) "exec "}${app.run}
  '';

  ecosystem = pkgs.writeText "ecosystem.json" (builtins.toJSON {
    apps = lib.mapAttrsToList (name: app: {
      inherit name;
      script = "${launcher name app}";
      interpreter = "none";
      time = true; # timestamps in logs
      exp_backoff_restart_delay = 1000; # back off when crashing
    }) apps;
  });

  credentials = lib.concatLists (lib.mapAttrsToList (name: app:
    lib.mapAttrsToList (dest: source: "${secretId name dest}:${source}") (app.secrets or { })
    ++ lib.optional (app ? envFile) "${secretId name "env"}:${app.envFile}"
  ) apps);

  python = pkgs.python3.withPackages (ps: [ ps.textual ]);
  asApps = "sudo -u myapps env HOME=${home} PM2_HOME=${home}/.pm2";

  # "myapps" opens the monitor; other arguments go to pm2
  myapps = pkgs.writeShellScriptBin "myapps" ''
    cd /
    case "''${1:-monit}" in
      update)
        sudo nixos-rebuild switch --option tarball-ttl 0 && sudo systemctl restart myapps ;;
      monit) exec ${asApps} TERM="$TERM" COLORTERM="$COLORTERM" ${python}/bin/python ${./monitor.py} ${pkgs.pm2}/bin/pm2 ;;
      *) exec ${asApps} ${pkgs.pm2}/bin/pm2 "$@" ;;
    esac
  '';
in
{
  users.users.myapps = { isSystemUser = true; group = "myapps"; inherit home; };
  users.groups.myapps = { };

  systemd.services.myapps = {
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = { HOME = home; PM2_HOME = "${home}/.pm2"; PYTHONUNBUFFERED = "1"; PIP_DISABLE_PIP_VERSION_CHECK = "1"; };
    path = [ pkgs.getconf ]; # pm2 needs this to measure memory
    serviceConfig = {
      User = "myapps";
      StateDirectory = "myapps";
      LoadCredential = credentials;
      ExecStart = "${pkgs.pm2}/bin/pm2-runtime start ${ecosystem}";
      Restart = "always";
      RestartSec = 10;
    };
  };

  # Say exactly which secret files are missing, before systemd fails on them
  system.activationScripts.myappsSecrets = lib.concatStrings (lib.mapAttrsToList (name: app:
    lib.concatMapStrings (file: ''
      if [ ! -f ${lib.escapeShellArg file} ]; then
        printf '\033[1;31mMYAPPS ERROR: app %s needs a missing file: %s\033[0m\n' ${lib.escapeShellArg name} ${lib.escapeShellArg file} >&2
        printf '\033[1;33m  Create it with sudoedit, or remove it from apps.nix\033[0m\n' >&2
      fi
    '') (builtins.attrValues (app.secrets or { }) ++ lib.optional (app ? envFile) app.envFile)
  ) apps);

  # Stop log files growing forever
  services.logrotate.settings.myapps = {
    files = "${home}/.pm2/logs/*.log";
    su = "myapps myapps";
    frequency = "daily";
    rotate = 7;
    compress = true;
    copytruncate = true;
    missingok = true;
  };

  environment.systemPackages = [
    myapps
  ];

  programs.bash.interactiveShellInit = ''
    _myapps() {
      local cur="''${COMP_WORDS[COMP_CWORD]}" words=""
      if [ "$COMP_CWORD" -eq 1 ]; then
        words="monit list logs restart stop start update"
      elif [ "$COMP_CWORD" -eq 2 ]; then
        case "''${COMP_WORDS[1]}" in
          logs|restart|stop|start) words="${toString (builtins.attrNames apps)}" ;;
        esac
      fi
      COMPREPLY=( $(compgen -W "$words" -- "$cur") )
    }
    complete -F _myapps myapps
    echo "Apps: 'myapps' to monitor, 'myapps update' to update"
  '';
}
