{ config, pkgs, lib, ... }:

{
  imports = [
    ./hardware.nix
    ./disko.nix
    ../../modules/backups.nix
    ../../modules/pihole.nix
    ../../modules/safe-rebuild.nix
  ];

  resticBackups.server = true;

  networking.hostName = "oak";

  # Gathers everything inside the house once a minute and sends it to
  # status.weissfamily.us. Its tokens live in /etc/status/env.
  services.weiss-status.hub = {
    enable = true;
    sensors = {
      sparrow = [ "http://sparrow:9100/metrics" "http://sparrow:9633/metrics" ];
      elm = [ "http://elm:9100/metrics" "http://elm:9633/metrics" ];
      oak = [ "http://127.0.0.1:9100/metrics" "http://127.0.0.1:9633/metrics" ];
      pika = [ "http://pika:9100/metrics" ];
      wolf = [ "http://wolf:9100/metrics" ];
      pip = [ "http://pip:9100/metrics" ];
    };
    agents = {
      sparrow = "http://sparrow:9101/";
      elm = "http://elm:9101/";
      pika = "http://pika:9101/";
    };
  };

  # Pika's backup for the tailnet. resolved keeps 127.0.0.53, so FTL binds each address instead of the
  # wildcard, and picks up tailscale0 whenever it appears.
  services.pihole-ftl.settings.misc.dnsmasq_lines = [ "bind-dynamic" ];

  # Agents run on the Macs and elm. Every npm global is supply chain exposure
  # on a server that never uses it.
  npm.globalPackages = lib.mkForce [ ];
  networking.networkmanager.enable = false;

  # Tailscale on Linux sends to a peer's IPv6 link-local address without its
  # interface zone, so replies to LAN peers never arrive. Without IPv6 on eno1
  # Tailscale can only pick working paths.
  # https://github.com/tailscale/tailscale/issues/21411
  boot.kernel.sysctl."net.ipv6.conf.eno1.disable_ipv6" = 1;

  # Every client pins oak's host keys, including the ECDSA one NixOS skips by default.
  services.openssh.hostKeys = [
    { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; }
    { type = "rsa"; bits = 4096; path = "/etc/ssh/ssh_host_rsa_key"; }
    { type = "ecdsa"; path = "/etc/ssh/ssh_host_ecdsa_key"; }
  ];

  # pip pushes its Postgres dumps to /var/pip/pg-backup over sftp. The chroot
  # keeps its unattended key away from every other file on oak.
  users.users.pip = {
    isSystemUser = true;
    group = "pip";
    home = "/var/empty";
    openssh.authorizedKeys.keys = [ "restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKFQ1CCxRjR9eT2fh51oqbrV6lrcnaAhphAJBRkQC9Qy pg-backup@pip" ];
  };
  users.groups.pip = { };
  services.openssh.settings.AllowGroups = [ "pip" ];
  services.openssh.extraConfig = ''
    Match User pip
      ChrootDirectory /var/pip
      ForceCommand internal-sftp
  '';
  systemd.tmpfiles.rules = [
    "d /var/pip 0755 root root -"
    "d /var/pip/pg-backup 0700 pip pip -"
  ];

  # Homecloud backup keeper: receives encrypted backups and never deletes them
  users.groups.homecloud = { };
  users.users.homecloud = {
    isSystemUser = true;
    group = "homecloud";
  };
  # A switch restarts tailscaled, so the Tailscale IP can vanish while the
  # keeper starts. FreeBind holds the port without the IP being assigned yet.
  systemd.sockets.homecloud-keeper = {
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "100.91.63.11:8446" ];
    socketConfig.FreeBind = true;
  };
  systemd.services.homecloud-keeper = {
    description = "Homecloud backup keeper";
    unitConfig.ConditionPathExists = "/var/lib/homecloud-keeper/bin/rest-server";
    serviceConfig = {
      User = "homecloud";
      Group = "homecloud";
      ExecStart = "/var/lib/homecloud-keeper/bin/rest-server --path /var/lib/homecloud-keeper/data --listen 100.91.63.11:8446 --append-only --htpasswd-file /var/lib/homecloud-keeper/htpasswd";
      Restart = "always";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      PrivateTmp = true;
      PrivateDevices = true;
      ReadWritePaths = [ "/var/lib/homecloud-keeper/data" ];
    };
  };

  hardware.cpu.amd.updateMicrocode = true;
  zramSwap.enable = true;

  system.stateVersion = "26.05";
}
