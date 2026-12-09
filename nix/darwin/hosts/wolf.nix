{ pkgs, ... }:

let
  rotatePython = pkgs.python3.withPackages (ps: [ ps.fastapi ps.httpx ps.uvicorn ]);
  rotateDir = "/Users/mikaelweiss/.local/share/claude-rotate";
  goCacheTrim = import ../../go-cache-trim.nix pkgs;
  # oMLX reads idle model unloading from settings.json only (no CLI flag or env var).
  omlxStart = pkgs.writeShellApplication {
    name = "omlx-start";
    runtimeInputs = [ pkgs.coreutils pkgs.jq ];
    text = ''
      settings="/Users/mikaelweiss/.omlx/settings.json"
      mkdir -p "$(dirname "$settings")"
      tmp="$(mktemp "$settings.XXXXXX")"
      trap 'rm -f "$tmp"' EXIT
      chmod 600 "$tmp"
      if [ -f "$settings" ]; then
        jq '.idle_timeout.idle_timeout_seconds = 1800' "$settings" > "$tmp"
      else
        jq -n '{ idle_timeout: { idle_timeout_seconds: 1800 } }' > "$tmp"
      fi
      mv "$tmp" "$settings"
      trap - EXIT
      exec /Users/mikaelweiss/.local/share/omlx/venv/bin/omlx serve \
        --model-dir /Users/mikaelweiss/.local/share/omlx/models \
        --host 127.0.0.1 \
        --port 11435 \
        --paged-ssd-cache-dir /Users/mikaelweiss/.local/share/omlx/kv-cache \
        --paged-ssd-cache-max-size 20GB \
        --memory-guard off
    '';
  };
in
{
  networking.hostName = "wolf";
  networking.computerName = "wolf";
  networking.localHostName = "wolf";

  # It sits on a shelf, so it never sleeps and comes back on its own after an outage.
  power.sleep.computer = "never";
  power.restartAfterPowerFailure = true;

  # Every machine's claude talks to this proxy, which rotates across the
  # subscription tokens in rotateDir/tokens. Kept out of ~/code so mutagen
  # never copies the tokens to other machines. It listens on localhost only:
  # the macOS firewall drops inbound connections to unsigned nix binaries, so
  # `tailscale serve --tcp 8484 tcp://127.0.0.1:8484` exposes it to the tailnet.
  launchd.daemons.claude-rotate = {
    serviceConfig = {
      UserName = "mikaelweiss";
      EnvironmentVariables.HOME = "/Users/mikaelweiss";
      WorkingDirectory = rotateDir;
      ProgramArguments = [
        "/bin/sh"
        "-c"
        "/bin/wait4path /nix/store && exec ${rotatePython}/bin/python3 ${rotateDir}/rotator.py"
      ];
      RunAtLoad = true;
      KeepAlive = true;
      ThrottleInterval = 15;
      StandardOutPath = "/tmp/claude-rotate.log";
      StandardErrorPath = "/tmp/claude-rotate.log";
    };
  };

  # Oak reads wolf's health from this sensor. The macOS firewall drops inbound
  # connections to unsigned nix binaries, so it listens on localhost and
  # `tailscale serve --bg --tcp 9100 tcp://127.0.0.1:9100` exposes it to the tailnet.
  launchd.daemons.node-exporter.serviceConfig = {
    ProgramArguments = [
      "/bin/sh"
      "-c"
      "/bin/wait4path /nix/store && exec ${pkgs.prometheus-node-exporter}/bin/node_exporter --web.listen-address=127.0.0.1:9100"
    ];
    RunAtLoad = true;
    KeepAlive = true;
    StandardErrorPath = "/tmp/node-exporter.log";
  };

  users.users.mikaelweiss.openssh.authorizedKeys.keys = import ../../hub-keys.nix;

  # pip pushes its Postgres dumps to /private/var/pip/pg-backup over sftp. The
  # chroot keeps its unattended key away from every other file on wolf.
  users.knownUsers = [ "pip" ];
  users.users.pip = {
    uid = 550;
    home = "/private/var/empty_1";
    # Login fails PAM's account check unless the shell is in /etc/shells. The
    # chroot has no binaries and ForceCommand runs internal-sftp, so it never runs.
    shell = "/bin/sh";
    openssh.authorizedKeys.keys = [ "restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKFQ1CCxRjR9eT2fh51oqbrV6lrcnaAhphAJBRkQC9Qy pg-backup@pip" ];
  };
  # The included file ends inside this Match unless Match all closes it.
  services.openssh.extraConfig = ''
    Match User pip
      ChrootDirectory /private/var/pip
      ForceCommand internal-sftp
    Match all
  '';
  system.activationScripts.postActivation.text = ''
    install -d -m 0755 -o root -g wheel /private/var/pip
    install -d -m 0700 -o pip -g staff /private/var/pip/pg-backup
    # Remote Login admits admins only, so pip joins its access group.
    dseditgroup -o edit -a pip -t user com.apple.access_ssh
  '';

  # Builds from GitHub so the nightly run never touches the checkout mutagen syncs.
  # The command names no store path, so a switch never reloads this daemon mid-run.
  launchd.daemons.nightly-rebuild.serviceConfig = {
    EnvironmentVariables.PATH = "/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin";
    ProgramArguments = [
      "/bin/sh"
      "-c"
      "/bin/wait4path /nix/store && exec darwin-rebuild switch --refresh --flake 'github:mikaelweiss/dotfiles?dir=nix#wolf'"
    ];
    StartCalendarInterval = [{ Hour = 4; Minute = 0; }];
    StandardOutPath = "/tmp/nightly-rebuild.log";
    StandardErrorPath = "/tmp/nightly-rebuild.log";
  };

  # The Aspen runners share one Go build cache.
  launchd.daemons.go-cache-trim.serviceConfig = {
    UserName = "mikaelweiss";
    ProgramArguments = [
      "/bin/sh"
      "-c"
      "/bin/wait4path /nix/store && exec ${goCacheTrim}/bin/go-cache-trim /Users/mikaelweiss/actions-runner-cache/go-build"
    ];
    RunAtLoad = true;
    StartInterval = 3600;
    StandardOutPath = "/tmp/go-cache-trim.log";
    StandardErrorPath = "/tmp/go-cache-trim.log";
  };

  # The runners need Docker after every restart. Docker's own start-at-login
  # setting lives in a Group Container that macOS blocks Terminal from writing.
  launchd.user.agents.docker-desktop.serviceConfig = {
    ProgramArguments = [ "/usr/bin/open" "-g" "-a" "Docker" ];
    RunAtLoad = true;
  };

  # Localhost only so tailscale serve exposes it to the tailnet over HTTPS without
  # firewall issues. User agent so Metal GPU access stays in the login session.
  launchd.user.agents.omlx.serviceConfig = {
    ProgramArguments = [
      "/bin/sh"
      "-c"
      "/bin/wait4path /nix/store && exec ${omlxStart}/bin/omlx-start"
    ];
    RunAtLoad = true;
    KeepAlive = true;
    ThrottleInterval = 15;
    StandardOutPath = "/tmp/omlx.log";
    StandardErrorPath = "/tmp/omlx.log";
  };

  homebrew.brews = [
    "tailscale"
    "openjdk@21" # setup/wolf points the runners' JAVA_HOME here for the Android builds
  ];

  homebrew.casks = [
    "docker-desktop"
  ];
}
