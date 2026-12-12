# GitHub Actions runner for Aspen Grove's Linux Docker and release builds. Only jobs
# that ask for the aspen-linux label run here: without the default labels,
# the Mac runners' `runs-on: self-hosted` jobs never land on this machine.
# The aarch64 release build bundles its AppImage in an emulated container, since
# Tauri can't cross-compile one.
#
# A runner registers with the token in tokenFile when its settings change.
# Registration tokens last an hour, so write a fresh one before changing them:
#   gh api -X POST repos/mikaelweiss/aspen-grove/actions/runners/registration-token --jq .token | tr -d '\n' \
#     | ssh elm 'sudo install -m 600 -o aspen-runner -g aspen-runner /dev/stdin /var/lib/aspen-runner/token'
{ config, lib, pkgs, ... }:

let
  user = "aspen-runner";
  home = "/var/lib/aspen-runner";
  runner = name: {
    enable = true;
    inherit name user;
    url = "https://github.com/mikaelweiss/aspen-grove";
    tokenFile = "${home}/token";
    tokenType = "registration";
    noDefaultLabels = true;
    extraLabels = [ "aspen-linux" ];
    replace = true;
    workDir = "${home}/${name}";
    extraPackages = with pkgs; [ docker awscli2 jq openssl util-linux e2fsprogs curl ];
    # Docker's socket belongs to the docker group, which PrivateUsers hides.
    # rootfs.sh needs user/mount namespaces and setuid newuidmap/newgidmap.
    serviceOverrides = {
      PrivateUsers = false;
      RestrictNamespaces = false;
      NoNewPrivileges = false;
      RestrictSUIDSGID = false;
      ProtectKernelTunables = false;
      ProtectKernelLogs = false;
      ProtectHostname = false;
      ProtectProc = "default";
      UMask = "0022";
      CapabilityBoundingSet = lib.mkForce [ "~" ];
      SystemCallFilter = lib.mkForce [ ];
      Restart = lib.mkForce "on-failure";
      RestartSec = "10s";
    };
  };
in
{
  virtualisation.docker.enable = true;
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];
  # Containers need an emulator they can run without the host's libraries.
  boot.binfmt.preferStaticEmulators = true;

  users.users.${user} = {
    isSystemUser = true;
    group = user;
    extraGroups = [ "docker" ];
    subUidRanges = [ { startUid = 200000; count = 65536; } ];
    subGidRanges = [ { startGid = 200000; count = 65536; } ];
    inherit home;
    createHome = true;
  };
  users.groups.${user} = { };

  systemd.tmpfiles.rules = [
    "d ${home}/elm-1 0750 ${user} ${user} -"
  ];

  services.github-runners = {
    aspen-linux-1 = runner "elm-1";
  };

  # Ubuntu chroots run by rootfs.sh inherit PATH and expect standard FHS bin dirs.
  systemd.services.github-runner-aspen-linux-1.path = [ "/usr/local" "/usr" "" ];

  # Each runner keeps its own Go build cache under its work directory.
  systemd.services.go-cache-trim = {
    description = "Bound the Aspen runner's Go build cache";
    serviceConfig = {
      Type = "oneshot";
      User = user;
      ExecStart = "${import ../../go-cache-trim.nix pkgs}/bin/go-cache-trim ${home}/elm-1/actions-runner-cache/go-build";
    };
  };

  systemd.timers.go-cache-trim = {
    description = "Hourly Go build cache trim";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };

  systemd.services.aspen-docker-cleanup = {
    description = "Clean up Aspen CI Docker artifacts";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
    path = with pkgs; [ config.virtualisation.docker.package coreutils ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -euo pipefail

      cutoff=$(( $(date +%s) - 2 * 3600 ))
      while read -r id name; do
        [ -z "$id" ] && continue
        case "$name" in
          aspen-ch-cache-probes-*|ch-backend-registry-*|aspen-prf-0123456789abcdefghijklmnop-*)
            created=$(docker inspect --format '{{.Created}}' "$id" 2>/dev/null) || continue
            created_ts=$(date -d "$created" +%s 2>/dev/null) || continue
            if [ "$created_ts" -lt "$cutoff" ]; then
              docker rm -f "$id" || true
            fi
            ;;
        esac
      done < <(docker ps -a --format '{{.ID}} {{.Names}}')

      while read -r img; do
        [ -z "$img" ] && continue
        case "$img" in
          127.0.0.1:*/aspen-run-image:*|127.0.0.1:*/library/aspen-cache-probe:*|aspen-run-image:ch-*)
            docker rmi "$img" 2>/dev/null || true
            ;;
        esac
      done < <(docker images --format '{{.Repository}}:{{.Tag}}')

      docker image prune -f --filter until=6h

      # Separate from autoPrune because Docker rejects --volumes with --filter=until.
      docker volume prune -f
    '';
  };

  systemd.timers.aspen-docker-cleanup = {
    description = "Hourly Aspen CI Docker cleanup";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };
}
