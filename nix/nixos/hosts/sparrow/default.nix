{ config, pkgs, lib, ... }:

{
  imports = [
    ./hardware.nix
    ./disko.nix
    ../../modules/sites.nix
    ../../modules/dev-dash.nix
    ../../modules/aspen-figcraft.nix
    ../../modules/cloudflared.nix
    ../../modules/minecraft.nix
    ../../modules/backups.nix
    ../../modules/dvd-ripping.nix
    ../../modules/auto-upgrade.nix
  ];

  resticBackups.sparrowState = true;
  minecraft.public = true;
  minecraft.private = true;
  minecraft.shire = true;
  minecraft.hungerGames = true;
  # Bedrock players cannot wake a sleeping server.
  minecraft.alwaysOn = [ "the-shire" "hunger-games" ];
  resticBackups.minecraftPath = "/var/lib/minecraft";

  networking.hostName = "sparrow";

  services.weiss-status.agent = let
    sites = [ "portfolio" "weisssolutions" "lunchninja" "asher" "pmgforrms" "rachelportfolio" "rubrix" "vault" "mikaelmc" "corpus" "orbit" "parlance" "sitecompare" "tally" "bcresources" "askpip" "chronk" "webhook" ];
    servers = [ "the-shire" "hunger-games" "rexburg-friends" "skyblock" "minecraft-server" ];
  in {
    enable = true;
    units = sites ++ [ "postgresql" "cloudflared-tunnel-a799dbbd-a209-44f5-a997-e4b90226ece9" "aspen-figcraft-kits-server" "aspen-figcraft-relay" "podman-the-shire" "podman-hunger-games" "weiss-status-server" "weiss-status-console" ]
      ++ map (n: "lazymc-${n}") (lib.subtractLists config.minecraft.alwaysOn servers);
    logUnits = sites;
    minecraft = map (n: { id = n; container = n; data = "/var/lib/minecraft/${n}/data"; }) servers;
  };

  # Stores what oak reports, sends alerts, and serves status.weissfamily.us through the tunnel.
  # Its secrets live in /etc/status/server.env.
  services.weiss-status.server.enable = true;

  # Elm pulls disc rips from sparrow.
  users.users.mikaelweiss.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOblJ/RxhoeC0kmf1Q0WUK9AXoH9aY3ZMzGmaOctgy/S mikaelweiss@elm"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE0J9Num98WtcHsDbuHYL7y7/dix31L723xLqrgpgybY mikaelweiss@wolf"
  ];

  # Agents run on the Macs and elm. Every npm global is supply chain exposure
  # on a server that never uses it.
  npm.globalPackages = lib.mkForce [ ];

  # The router's port forwards point here, so reserve this address on it.
  networking.networkmanager.enable = false;
  networking.useDHCP = true;

  # SSH reaches sparrow over Tailscale, not LAN or WAN.
  services.openssh.openFirewall = false;

  # Tailscale on Linux sends to a peer's IPv6 link-local address without its
  # interface zone, so replies to LAN peers never arrive. Without IPv6 on eno1
  # Tailscale can only pick working paths.
  # https://github.com/tailscale/tailscale/issues/21411
  boot.kernel.sysctl."net.ipv6.conf.eno1.disable_ipv6" = 1;

  zramSwap.enable = true;

  fonts.packages = with pkgs; [ dejavu_fonts liberation_ttf noto-fonts ];

  system.stateVersion = "25.11";
}
