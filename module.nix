{ config, lib, pkgs, ... }:
let
  apps = import ./apps.nix pkgs;
  home = "/var/lib/myapps";
  secretId = app: dest: builtins.hashString "sha256" "${app}/${dest}";

  # Fetch, add secrets, build, then run one app
  launcher = name: app: pkgs.writeShellScript "myapps-${name}" ''
    set -eo pipefail
    export PATH=${lib.makeBinPath ([ pkgs.git pkgs.coreutils pkgs.bash ] ++ (app.packages or [ ]))}:$PATH

    mkdir -p ${home}/${name}
    cd ${home}/${name}
    [ -d .git ] || git init -q
    git remote remove origin 2>/dev/null || true
    git remote add origin ${lib.escapeShellArg app.repo}
    if git fetch --depth 1 origin ${lib.escapeShellArg (app.ref or "HEAD")}; then
      git reset --hard FETCH_HEAD
    else
      echo "fetch failed, using the existing checkout"
      git rev-parse --verify HEAD
    fi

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

  # Run pm2 commands against the server's pm2
  myapps = pkgs.writeShellScriptBin "myapps" ''
    cd /
    exec sudo -u myapps env HOME=${home} PM2_HOME=${home}/.pm2 ${pkgs.pm2}/bin/pm2 "$@"
  '';
in
{
  users.users.myapps = { isSystemUser = true; group = "myapps"; inherit home; };
  users.groups.myapps = { };

  systemd.services.myapps = {
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = { HOME = home; PM2_HOME = "${home}/.pm2"; PYTHONUNBUFFERED = "1"; };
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
    (pkgs.writeShellScriptBin "upd-myapps" ''
      set -e
      sudo nixos-rebuild switch --option tarball-ttl 0
      sudo systemctl restart myapps
    '')
  ];

  programs.bash.interactiveShellInit = ''
    echo "Apps: 'myapps monit' to monitor, 'myapps logs' for logs, 'upd-myapps' to update"
  '';
}
