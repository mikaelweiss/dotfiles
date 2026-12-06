{ config, pkgs, lib, ... }:

let
  user = "aspen-figcraft";
  baseDir = "/opt/aspen-figcraft";
  stateDir = "/var/lib/aspen-figcraft";

  sandbox = {
    ProtectSystem = "strict";
    ReadWritePaths = [ stateDir ];
    ReadOnlyPaths = [ baseDir ];
    ProtectHome = true;
    InaccessiblePaths = [ "/Users" ];
    PrivateTmp = true;
    PrivateDevices = true;
    NoNewPrivileges = true;
    RestrictSUIDSGID = true;
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    LockPersonality = true;
    RemoveIPC = true;
    RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    SystemCallErrorNumber = "EPERM";
    UMask = "0077";
  };

  prepareServer = pkgs.writeShellScript "prepare-aspen-figcraft-kits" ''
    set -euo pipefail
    install -d -m 700 "${stateDir}/server"
    if [ ! -s "${stateDir}/server/server.key" ]; then
      ${pkgs.openssl}/bin/openssl rand -hex 32 > "${stateDir}/server/server.key"
      chmod 600 "${stateDir}/server/server.key"
    fi
    cat > "${stateDir}/server.toml" <<'EOF'
max_file_mb = 512
public_url = "wss://figcraft-kits.aspengrove.app/"
EOF
    chmod 600 "${stateDir}/server.toml"
  '';
in
{
  imports = [ ./dmz.nix ];

  users.users.${user} = {
    isSystemUser = true;
    group = user;
    home = stateDir;
  };
  users.groups.${user} = { };
  dmz.users = [ user ];

  systemd.tmpfiles.rules = [
    "d ${baseDir} 0755 root root -"
    "d ${baseDir}/bin 0755 root root -"
    "d ${baseDir}/kits 0755 root root -"
  ];

  systemd.services.aspen-figcraft-kits-server = {
    description = "Aspen Grove shared FigCraft UI kits server";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      User = user;
      Group = user;
      StateDirectory = "aspen-figcraft";
      StateDirectoryMode = "0700";
      ExecStartPre = "${prepareServer}";
      ExecStart = "${baseDir}/bin/figcraft-server --config ${stateDir}/server.toml --listen 127.0.0.1:4015 --data ${stateDir}/server";
      Restart = "on-failure";
      RestartSec = 5;
      TimeoutStopSec = 30;
    } // sandbox;
  };

  systemd.services.aspen-figcraft-relay = {
    description = "Aspen Grove FigCraft WebSocket relay and public UI kits proxy";
    after = [ "network.target" "aspen-figcraft-kits-server.service" ];
    wants = [ "aspen-figcraft-kits-server.service" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      LISTEN_ADDR = "127.0.0.1:4014";
      KITS_LISTEN_ADDR = "127.0.0.1:4016";
      KITS_UPSTREAM_URL = "ws://127.0.0.1:4015/";
      KITS_SERVER_KEY_FILE = "${stateDir}/server/server.key";
      KITS_PUBLIC_URL = "wss://figcraft-kits.aspengrove.app/";
      KITS_WEB_URL = "https://figcraft.aspengrove.app";
      KITS_DIR = "${baseDir}/kits";
      KITS_STATE_FILE = "${stateDir}/kits-state.json";
      KITS_ANDROID_LIBRARY_ID = "3cca5485b4dd99db";
    };
    serviceConfig = {
      Type = "simple";
      User = user;
      Group = user;
      StateDirectory = "aspen-figcraft";
      StateDirectoryMode = "0700";
      ExecStart = "${baseDir}/bin/aspen-cloud figcraft-relay";
      Restart = "on-failure";
      RestartSec = 5;
    } // sandbox;
  };
}
