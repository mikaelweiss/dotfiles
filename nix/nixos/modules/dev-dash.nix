{ config, pkgs, ... }:

let
  state = "/var/lib/dev-dash";
  socket = "/run/dev-dash/http.sock";
  aspen = pkgs.fetchurl {
    url = "https://updates.aspengrove.app/aspen/0.66.0/aspen-cli-0.66.0-linux-x86_64";
    hash = "sha256-Nhf+2MaGpzFszBQNA1ID2VqMV4oNK1Lk8xCmEaN/dOk=";
  };
  tools = [
    pkgs.gh
    (pkgs.runCommand "aspen-cli-0.66.0" { } ''
      install -Dm755 ${aspen} "$out/bin/aspen"
    '')
  ];
  login = pkgs.writeShellApplication {
    name = "dev-dash-login";
    runtimeInputs = tools;
    text = ''
      if ! gh auth status --hostname github.com >/dev/null 2>&1; then
        gh auth login --hostname github.com --web --git-protocol https
      fi
      account=$(cat /opt/dev-dash/account)
      if ! aspen whoami --account "$account" --no-input >/dev/null 2>&1; then
        echo "Sign in to Aspen as $account"
        aspen login --no-browser
      fi
      aspen whoami --account "$account" --no-input >/dev/null
      echo "Connected. Dev Dash will retry automatically."
    '';
  };
in
{
  users.groups.dev-dash = { };
  users.users.dev-dash = {
    isSystemUser = true;
    group = "dev-dash";
    home = state;
  };

  environment.systemPackages = [
    (pkgs.writeShellScriptBin "dev-dash-login" ''
      exec /run/wrappers/bin/sudo -Hu dev-dash ${login}/bin/dev-dash-login
    '')
  ];

  # The private checkout and account configuration stay outside the public flake.
  systemd.tmpfiles.rules = [ "d /opt/dev-dash 0750 root dev-dash -" ];
  services.postgresql.ensureDatabases = [ "dev-dash" ];
  services.postgresql.ensureUsers = [
    { name = "dev-dash"; ensureDBOwnership = true; }
  ];

  systemd.services.dev-dash = {
    description = "Dev Dash";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" "postgresql.service" ];
    requires = [ "postgresql.service" ];
    path = tools;
    environment = {
      HOME = state;
      RELEASE_DISTRIBUTION = "none";
      RELEASE_TMP = "/run/dev-dash";
      DEV_DASH_STATE = state;
      DEV_DASH_SOCKET = socket;
    };
    serviceConfig = {
      EnvironmentFile = "/etc/dev-dash/env";
      User = "dev-dash";
      Group = "dev-dash";
      ExecStartPre = ''/opt/dev-dash/release/bin/dev_dash eval "DevDash.Release.migrate()"'';
      ExecStart = "/opt/dev-dash/release/bin/dev_dash start";
      WorkingDirectory = "/opt/dev-dash";
      StateDirectory = "dev-dash";
      StateDirectoryMode = "0700";
      RuntimeDirectory = "dev-dash";
      RuntimeDirectoryMode = "0700";
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      InaccessiblePaths = [ "/Users" ];
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      CapabilityBoundingSet = "";
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" "AF_NETLINK" ];
      MemoryMax = "1G";
    };
  };

  systemd.services.dev-dash-serve = {
    description = "Serve Dev Dash over Tailscale";
    wantedBy = [ "multi-user.target" ];
    wants = [ "tailscaled.service" "dev-dash.service" ];
    after = [ "tailscaled.service" "dev-dash.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${config.services.tailscale.package}/bin/tailscale serve --bg --https=9443 unix:${socket}";
      Restart = "on-failure";
      RestartSec = 10;
    };
  };
}
