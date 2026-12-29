# Nobody can reach this machine's console, so a bad switch must undo itself.
# A timer switches back to the previous system unless the switch is kept.
# By hand, a fresh SSH session keeps it, which proves people can still get in.
# At night nobody is there, so passing the health check keeps it.
{ config, pkgs, ... }:

let
  safeRebuild = pkgs.writeShellApplication {
    name = "safe-rebuild";
    # Nix fetches the private status repo with git over ssh.
    runtimeInputs = [ config.nix.package config.services.tailscale.package config.programs.ssh.package pkgs.gitMinimal pkgs.systemd pkgs.coreutils ];
    text = ''
      revert=nix-rebuild-revert
      profile=/nix/var/nix/profiles/system
      toplevel=nixosConfigurations.${config.networking.hostName}.config.system.build.toplevel

      case ''${1:-} in
        keep)
          if ! systemctl is-active -q $revert.timer; then
            echo "No revert is pending. Running: $(readlink -f /run/current-system)"
            exit 1
          fi
          systemctl stop $revert.timer && echo "Kept $(readlink -f $profile)."
          exit ;;
        switch) build=(nix build --no-link --print-out-paths "$2#$toplevel") ;;
        nightly) build=(nix build --no-link --print-out-paths --refresh "github:mikaelweiss/dotfiles?dir=nix#$toplevel") ;;
        *) echo "Usage: safe-rebuild switch <flake> | nightly | keep" >&2; exit 2 ;;
      esac

      if systemctl is-active -q $revert.timer; then
        echo "A revert is pending. Run 'nix-rebuild-oak keep' from a new SSH session, or let it revert."
        exit 1
      fi

      old=$(readlink -f $profile)
      new=$("''${build[@]}")
      if [[ $new == "$old" ]]; then
        echo "Already up to date."
        exit
      fi

      # Units that failed under the bad system would fail every later health check.
      revert_now() {
        systemctl start $revert.service
        systemctl stop $revert.timer
        systemctl reset-failed
        exit 1
      }

      systemd-run --quiet --collect --on-active=10min --unit=$revert -p Type=oneshot \
        /bin/sh -c "$old/sw/bin/nix-env -p $profile --set $old && $old/bin/switch-to-configuration switch"
      # A transient unit keeps switching even if this SSH session drops mid-activation.
      if ! systemd-run --quiet --collect --wait --pipe --unit=nix-rebuild-switch \
        /bin/sh -c "$old/sw/bin/nix-env -p $profile --set $new && $new/bin/switch-to-configuration switch"; then
        echo "Switch failed. Reverting now."
        revert_now
      fi

      # The switch restarts tailscaled, which takes a few seconds to rejoin the tailnet.
      tailnet=0
      for _ in {1..12}; do
        tailscale ping --tsmp -c 1 --timeout 5s elm >/dev/null 2>&1 && { tailnet=1; break; }
        sleep 5
      done
      failed=$(systemctl --failed --no-legend | wc -l)
      if ! systemctl is-active -q sshd || ! systemctl is-active -q tailscaled || (( failed > 0 )) || (( ! tailnet )); then
        echo "Health check failed (failed units: $failed). Reverting now."
        revert_now
      fi

      if [[ $1 == nightly ]]; then
        systemctl stop $revert.timer
        echo "Switched to $new and kept it."
      else
        echo "Switched to $new."
        echo "Open a new SSH session and run 'nix-rebuild-oak keep' within 10 minutes, or it reverts."
      fi
    '';
  };
in
{
  environment.systemPackages = [ safeRebuild ];

  systemd.services.nightly-rebuild = {
    description = "Nightly rebuild from main";
    serviceConfig.Type = "oneshot";
    serviceConfig.ExecStart = "${safeRebuild}/bin/safe-rebuild nightly";
    # Restarting would kill the run that is switching.
    restartIfChanged = false;
  };
  systemd.timers.nightly-rebuild = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "04:00";
      RandomizedDelaySec = "30min";
      Persistent = true;
    };
  };
}
