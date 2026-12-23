{ config, pkgs, lib, ... }:

let
  cfg = config.minecraft;
  dataRoot = cfg.dataRoot;
  names = lib.optional cfg.private "minecraft-server"
    ++ lib.optionals cfg.public [ "rexburg-friends" "skyblock" ]
    ++ lib.optional cfg.shire "the-shire"
    ++ lib.optional cfg.hungerGames "hunger-games";

  version = "26.3";
  protocol = 777;
  publicPort = { minecraft-server = 25568; rexburg-friends = cfg.rexburgPort; skyblock = 25566; the-shire = 25567; hunger-games = 25569; };
  internalPort = { minecraft-server = 35565; rexburg-friends = 35566; skyblock = 35567; the-shire = 35568; hunger-games = 35569; };
  uid = 25565;
  lazyNames = lib.subtractLists cfg.alwaysOn names;
  units = map (n: "podman-${n}.service") lazyNames;

  # lazymc holds the public port of a lazy server. An always-on server holds it itself.
  gamePort = n: if lib.elem n cfg.alwaysOn
    then "${toString publicPort.${n}}:25565"
    else "127.0.0.1:${toString internalPort.${n}}:25565";

  # NetherNet signaling runs over TCP on Geyser's port, and STUN advertises
  # that port to players, so Geyser listens on its public port.
  bedrockPort = { rexburg-friends = 19132; skyblock = 19133; the-shire = 19134; hunger-games = 19135; };
  bedrockPorts = n: let p = toString bedrockPort.${n}; in [ "${p}:${p}/udp" "${p}:${p}/tcp" ];

  # Mods rewrite their configs on every start, so the overrides do too.
  setConfig = n: file: expr: ''
    conf=${dataRoot}/${n}/data/${file}
    if [ -f "$conf" ]; then
      ${pkgs.gnused}/bin/sed -i '${expr}' "$conf"
    fi
  '';
  setVoiceChat = n: setConfig n "config/voicechat/voicechat-server.properties";
  setGeyserPort = n: file: setConfig n file "s/^  port: 19132$/  port: ${toString bedrockPort.${n}}/";

  # Lists a server as a joinable world on a broadcaster Xbox account, so
  # console players, who cannot add servers, join it from their Friends tab.
  xboxBroadcast = pkgs.fetchurl {
    url = "https://github.com/MCXboxBroadcast/Broadcaster/releases/download/167/MCXboxBroadcastExtension.jar";
    hash = "sha256-zAlIU0lUhOAOXU+INt/AeRk9hWksTKXtEcF37GQY6ls=";
  };

  # Falling trees only for players tagged with /tag <player> add fallingtree.
  # The mod fills in its defaults around this on first start.
  fallingTreeConfig = pkgs.writeText "fallingtree.json" (builtins.toJSON { player.allowedTags = [ "fallingtree" ]; });

  # Upstream Geyser kicks a console when a second split-screen player joins.
  # The patch ports GeyserMC/Geyser#6689 onto this commit. docs/the-shire
  # covers updating it and removing it once Geyser merges split screen.
  geyserSource = pkgs.applyPatches {
    name = "geyser-splitscreen";
    src = pkgs.fetchFromGitHub {
      owner = "GeyserMC";
      repo = "Geyser";
      rev = "52e8a8ae5e476e8bd41b16c7b961c8e005c774ea";
      fetchSubmodules = true;
      hash = "sha256-lljrgPTRTNRiKKsV39zv230KOnqP6w7TQ7gsQHx8wzA=";
    };
    patches = [ ./geyser-splitscreen.patch ];
  };
  geyserKey = builtins.substring 0 16
    (builtins.hashString "sha256" (geyserSource.src.rev + builtins.hashFile "sha256" ./geyser-splitscreen.patch));
  geyserJar = "/var/lib/geyser-splitscreen/${geyserKey}.jar";
  geyserPaperJar = "/var/lib/geyser-splitscreen-paper/${geyserKey}.jar";
  # Gradle downloads Minecraft and its build plugins, which the Nix sandbox
  # forbids, so a service builds the jar once per source. The name ignores
  # nixpkgs so a system update does not rebuild it.
  buildGeyser = { state, jar, project, output }: {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = with pkgs; [ jdk25_headless bash coreutils findutils gnused gnugrep git ];
    environment = {
      HOME = "/tmp";
      GRADLE_USER_HOME = "/var/lib/${state}/gradle";
    };
    script = ''
      [ -f ${jar} ] && exit 0
      cp -r ${geyserSource} /tmp/geyser
      chmod -R u+w /tmp/geyser
      cd /tmp/geyser
      # Geyser's build reads its version from git.
      git init -q -b splitscreen
      git remote add origin https://github.com/GeyserMC/Geyser
      git add -A
      git -c user.name=sparrow -c user.email=sparrow@localhost commit -q -m "${geyserSource.src.rev} with split-screen"
      # Gradle's downloaded JDKs do not run on NixOS.
      bash ./gradlew --no-daemon --console=plain :${project}:build -x test \
        -Porg.gradle.java.installations.auto-download=false \
        -Porg.gradle.java.installations.paths=${pkgs.jdk21_headless.home},${pkgs.jdk25_headless.home}
      install -m 0644 ${output} ${jar}.part
      mv ${jar}.part ${jar}
      find /var/lib/${state} -maxdepth 1 -name '*.jar' ! -name ${builtins.baseNameOf jar} -delete
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      DynamicUser = true;
      StateDirectory = state;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      # Builds beside a running server, so it yields to it.
      Nice = 19;
      IOSchedulingClass = "idle";
      MemoryMax = "5G";
    };
  };

  # The latest Floodgate for Paper. Modrinth only has the Fabric one.
  floodgatePaper = pkgs.fetchurl {
    url = "https://download.geysermc.org/v2/projects/floodgate/versions/2.2.5/builds/143/downloads/spigot";
    name = "floodgate-spigot.jar";
    hash = "sha256-E54s9/vlzFjyUzwfxWA5XL8bfNMEZnxrGVN+FIbGKPE=";
  };

  # Written before the first start, since each plugin only writes its own defaults after it has bound its port.
  hungerGamesConfigs = pkgs.linkFarm "hunger-games-configs" {
    "voicechat/voicechat-server.properties" = pkgs.writeText "voicechat-server.properties" ''
      port=24457
      voice_host=
      enable_groups=false
    '';
    "Geyser-Spigot/config.yml" = pkgs.writeText "geyser.yml" ''
      bedrock:
        port: ${toString bedrockPort.hunger-games}
    '';
    "Geyser-Spigot/extensions/mcxboxbroadcast/config.yml" = pkgs.writeText "broadcast.yml" ''
      friend-sync:
        auto-friend: false
        expiry:
          enabled: false
    '';
  };

  # lazymc SIGKILLs this script when the server misses its start or stop
  # timeout, which skips the traps, so a watcher stops the container then.
  runContainer = n: pkgs.writeShellScript "run-${n}" ''
    systemctl start podman-${n}.service
    runner=$$
    ( while kill -0 "$runner" 2>/dev/null; do sleep 5; done; systemctl stop podman-${n}.service ) &
    watcher=$!
    trap 'systemctl stop podman-${n}.service' TERM INT
    trap 'kill "$watcher" 2>/dev/null' EXIT
    while systemctl is-active --quiet podman-${n}.service; do sleep 5 & wait $!; done
  '';

  # Nothing in the container runs as root, so an escape lands on an account
  # with no sudo. Podman's default 10s stop kills the server mid-save.
  containerOptions = [ "--stop-timeout=60" "--cap-drop=ALL" "--security-opt=no-new-privileges" ];

  lazymcConfig = n: (pkgs.formats.toml { }).generate "lazymc-${n}.toml" {
    public = {
      address = "0.0.0.0:${toString publicPort.${n}}";
      inherit version protocol;
    };
    server = {
      address = "127.0.0.1:${toString internalPort.${n}}";
      directory = "${dataRoot}/${n}/data";
      command = "${runContainer n}";
      freeze_process = false;
    };
    time.sleep_after = 900;
    advanced.rewrite_server_properties = false;
    config.version = pkgs.lazymc.version;
  };
in
{
  options.minecraft = {
    dataRoot = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/minecraft";
    };
    rexburgPort = lib.mkOption {
      type = lib.types.port;
      default = 25565;
    };
    private = lib.mkEnableOption "the tailnet-only minecraft-server";
    public = lib.mkEnableOption "the port-forwarded rexburg-friends and skyblock servers";
    shire = lib.mkEnableOption "the port-forwarded the-shire server";
    hungerGames = lib.mkEnableOption "the port-forwarded hunger-games server, which also lets in everyone on the Shire's whitelist";
    alwaysOn = lib.mkOption {
      type = lib.types.listOf (lib.types.enum [ "minecraft-server" "rexburg-friends" "skyblock" "the-shire" "hunger-games" ]);
      default = [ ];
      description = "Servers that run all the time instead of sleeping until a Java player joins.";
    };
  };

  imports = [ ./dmz.nix ];

  config = {
  users.users.minecraft = {
    isSystemUser = true;
    inherit uid;
    group = "minecraft";
  };
  users.groups.minecraft.gid = uid;
  dmz.users = [ "minecraft" ];

  # lazymc runs as minecraft and may only start and stop its own containers.
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function (action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" && subject.user == "minecraft"
          && ${builtins.toJSON units}.indexOf(action.lookup("unit")) >= 0
          && ["start", "stop"].indexOf(action.lookup("verb")) >= 0) {
        return polkit.Result.YES;
      }
    });
  '';

  boot.kernel.sysctl = {
    "net.ipv4.ip_forward" = 1;
    "net.ipv4.conf.all.forwarding" = 1;
  };

  virtualisation.podman.enable = true;

  virtualisation.oci-containers = {
    backend = "podman";

    containers = lib.mkMerge [
    (lib.mkIf cfg.private {
    # Tailnet-only. Not port-forwarded on purpose.
    minecraft-server = {
      image = "docker.io/itzg/minecraft-server:java25";
      ports = [ (gamePort "minecraft-server") "24456:24456/udp" ];
      volumes = [ "${dataRoot}/minecraft-server/data:/data" ];
      autoStart = lib.elem "minecraft-server" cfg.alwaysOn;
      user = "${toString uid}:${toString uid}";
      extraOptions = containerOptions;
      environment = {
        EULA = "TRUE";
        TYPE = "FABRIC";
        MEMORY = "2G";
        VERSION = version;
        # viafabric lets Java clients newer than `version` join. It only publishes alpha builds, so it is pinned.
        MODRINTH_PROJECTS = "fabric-api,fallingtree,journeymap,appleskin,x-to-xray,lithium,krypton,simple-voice-chat,servux,viafabric:wNLPnJK1";
        MODRINTH_ALLOWED_VERSION_TYPE = "beta";
        REMOVE_OLD_MODS = "FALSE";
      };
    };
    })
    (lib.mkIf cfg.public {
    # Public, on the default Java and Bedrock ports so players need no port.
    rexburg-friends = {
      image = "docker.io/itzg/minecraft-server:java25";
      ports = [ (gamePort "rexburg-friends") "24454:24454/udp" ] ++ bedrockPorts "rexburg-friends";
      volumes = [ "${dataRoot}/rexburg-friends/data:/data" ];
      autoStart = lib.elem "rexburg-friends" cfg.alwaysOn;
      user = "${toString uid}:${toString uid}";
      extraOptions = containerOptions;
      environment = {
        EULA = "TRUE";
        TYPE = "FABRIC";
        MEMORY = "2G";
        VERSION = version;
        # viafabric lets Java clients newer than `version` join. It only publishes alpha builds, so it is pinned.
        MODRINTH_PROJECTS = "geyser,floodgate,fabric-api,fallingtree,journeymap,appleskin,x-to-xray,lithium,krypton,simple-voice-chat,servux,viafabric:wNLPnJK1";
        MODRINTH_ALLOWED_VERSION_TYPE = "beta";
        ENFORCE_SECURE_PROFILE = "false";
        MOTD = "Rexburg Friends";
        PAUSE_WHEN_EMPTY_SECONDS = "0";
        ENABLE_WHITELIST = "TRUE";
      };
    };

    skyblock = {
      image = "docker.io/itzg/minecraft-server:java25";
      ports = [ (gamePort "skyblock") ] ++ bedrockPorts "skyblock";
      volumes = [ "${dataRoot}/skyblock/data:/data" ];
      autoStart = lib.elem "skyblock" cfg.alwaysOn;
      user = "${toString uid}:${toString uid}";
      extraOptions = containerOptions;
      environment = {
        EULA = "TRUE";
        TYPE = "PAPER";
        MEMORY = "2G";
        VERSION = version;
        # viaversion lets Java clients newer than `version` join. Pinned to a release, since beta allows its snapshots.
        MODRINTH_PROJECTS = "luckperms,vaultunlocked,placeholderapi,worldedit,worldguard,geyser,journeymap,viaversion:pUWEudRB";
        MODRINTH_ALLOWED_VERSION_TYPE = "beta";
        ENFORCE_SECURE_PROFILE = "false";
        PAUSE_WHEN_EMPTY_SECONDS = "0";
        MOTD = "SkyBlock";
        MAX_PLAYERS = "50";
        DIFFICULTY = "normal";
        SPAWN_PROTECTION = "0";
        ALLOW_FLIGHT = "true";
      };
    };
    })
    (lib.mkIf cfg.shire {
    the-shire = {
      image = "docker.io/itzg/minecraft-server:java25";
      ports = [ (gamePort "the-shire") "24455:24455/udp" ] ++ bedrockPorts "the-shire";
      volumes = [ "${dataRoot}/the-shire/data:/data" ];
      autoStart = lib.elem "the-shire" cfg.alwaysOn;
      user = "${toString uid}:${toString uid}";
      extraOptions = containerOptions;
      environment = {
        EULA = "TRUE";
        TYPE = "FABRIC";
        MEMORY = "4G";
        VERSION = version;
        # villager-ordinance is pinned to the build no-villager-pickup patches. docs/the-shire
        # viafabric lets Java clients newer than `version` join. It only publishes alpha builds, so it is pinned.
        MODRINTH_PROJECTS = "floodgate,fabric-api,fallingtree,journeymap,appleskin,x-to-xray,lithium,krypton,simple-voice-chat,jamlib,rightclickharvest,villager-ordinance:eWepVj2r,ferrite-core,chunky,spark,servux,viafabric:wNLPnJK1";
        MODRINTH_ALLOWED_VERSION_TYPE = "beta";
        ENFORCE_SECURE_PROFILE = "false";
        MOTD = "The Shire";
        PAUSE_WHEN_EMPTY_SECONDS = "0";
        # Bedrock and Java disagree on some collision shapes, so Bedrock players get kicked for floating.
        ALLOW_FLIGHT = "TRUE";
        ENABLE_WHITELIST = "TRUE";
        WHITELIST = "Moroni56,hogtide";
        # Keeps players added in game, such as Bedrock players added with /fwhitelist.
        EXISTING_WHITELIST_FILE = "MERGE";
        OPS = "Moroni56";
      };
    };
    })
    (lib.mkIf cfg.hungerGames {
    # Mikael's plugin, ~/code/minecraft/hunger-games. docs/hunger-games
    hunger-games = {
      image = "docker.io/itzg/minecraft-server:java25";
      ports = [ (gamePort "hunger-games") "24457:24457/udp" ] ++ bedrockPorts "hunger-games";
      volumes = [ "${dataRoot}/hunger-games/data:/data" ];
      autoStart = lib.elem "hunger-games" cfg.alwaysOn;
      user = "${toString uid}:${toString uid}";
      extraOptions = containerOptions;
      environment = {
        EULA = "TRUE";
        TYPE = "PAPER";
        INIT_MEMORY = "1G";
        MAX_MEMORY = "3G";
        VERSION = version;
        # viaversion lets Java clients newer than `version` join. Pinned to a release, since beta allows its snapshots.
        MODRINTH_PROJECTS = "simple-voice-chat,viaversion:kKCCUxhD";
        MODRINTH_ALLOWED_VERSION_TYPE = "beta";
        ENFORCE_SECURE_PROFILE = "false";
        PAUSE_WHEN_EMPTY_SECONDS = "0";
        MOTD = "The Hunger Games";
        MAX_PLAYERS = "60";
        DIFFICULTY = "normal";
        SPAWN_PROTECTION = "0";
        # Tributes rise out of the ground by levitating.
        ALLOW_FLIGHT = "TRUE";
        # The plugin makes its own worlds, so the main one stays empty.
        LEVEL_TYPE = "flat";
        GENERATOR_SETTINGS = builtins.toJSON { layers = [ ]; biome = "minecraft:the_void"; };
        GENERATE_STRUCTURES = "false";
        SIMULATION_DISTANCE = "8";
        ENABLE_WHITELIST = "TRUE";
        OPS = "Moroni56";
      };
    };
    })
    ];
  };

  systemd.services = lib.mkMerge [
  # A switch restarts any server whose config changed, so the nightly upgrade waits for empty servers.
  # A sleeping server has no container to ask, and nobody is on it.
  (lib.mkIf config.system.autoUpgrade.enable {
    nixos-upgrade.serviceConfig.ExecCondition = pkgs.writeShellScript "minecraft-servers-empty" ''
      for n in ${lib.escapeShellArgs names}; do
        players=$(${config.virtualisation.podman.package}/bin/podman exec "$n" rcon-cli list 2>/dev/null) || continue
        case $players in "There are 0 of"*) ;; *) echo "$n: $players"; exit 1 ;; esac
      done
    '';
  })
  # Podman pulls the image on first start, which raced DNS at boot.
  (lib.genAttrs (map (n: "podman-${n}") names) (_: {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
  })
  # lazymc holds the public port, starts the container when a player joins,
  # and stops it after 15 empty minutes.
  // lib.listToAttrs (map (n: lib.nameValuePair "lazymc-${n}" {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.systemd ];
    serviceConfig = {
      ExecStart = "${pkgs.lazymc}/bin/lazymc start --config ${lazymcConfig n}";
      Restart = "on-failure";
      TimeoutStopSec = 120;
      User = "minecraft";
      Group = "minecraft";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
      RestrictNamespaces = true;
      LockPersonality = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [ "@system-service" ];
    };
  }) lazyNames))
  # rexburg-friends holds voice chat's 24454, so the others need their own.
  # Without a voice_host, clients reach voice chat at whatever address they
  # joined by, which keeps the router's LAN-only name for sparrow working.
  (lib.mkIf cfg.private {
    podman-minecraft-server.preStart = setVoiceChat "minecraft-server" "s/^port=.*/port=24456/";
  })
  (lib.mkIf cfg.public {
    # Every Geyser build is named Geyser-Spigot.jar, and the image keeps a
    # file it already has, so removing it fetches the current build.
    podman-skyblock.preStart = ''
      rm -f ${dataRoot}/skyblock/data/plugins/Geyser-Spigot.jar
    '' + setGeyserPort "skyblock" "plugins/Geyser-Spigot/config.yml";
  })
  (lib.mkIf cfg.shire {
    geyser-splitscreen = buildGeyser {
      state = "geyser-splitscreen";
      jar = geyserJar;
      project = "fabric";
      output = "bootstrap/mod/fabric/build/libs/Geyser-Fabric.jar";
    };
    # Requires would restart the server whenever the build restarts. Without
    # the jar, the install in preStart fails and the server stays down.
    podman-the-shire.wants = [ "geyser-splitscreen.service" ];
    podman-the-shire.after = [ "geyser-splitscreen.service" ];
    podman-the-shire.preStart = setVoiceChat "the-shire" "s/^port=.*/port=24455/; s/^voice_host=.*/voice_host=/"
      + setGeyserPort "the-shire" "config/Geyser-Fabric/config.yml"
      # Mikael accepts the bot's friend requests himself, and friends stay through breaks.
      + setConfig "the-shire" "config/Geyser-Fabric/extensions/mcxboxbroadcast/config.yml"
        "s/^  auto-friend: true$/  auto-friend: false/; s/^    enabled: true$/    enabled: false/"
      + setConfig "the-shire" "config/fallingtree.json" "s/\"allowedTags\": \\[\\]/\"allowedTags\": [\"fallingtree\"]/"
      + ''
        [ -f ${dataRoot}/the-shire/data/config/fallingtree.json ] || install -D -m 0644 -o minecraft -g minecraft \
          ${fallingTreeConfig} ${dataRoot}/the-shire/data/config/fallingtree.json
        install -D -m 0644 -o minecraft -g minecraft ${xboxBroadcast} \
          ${dataRoot}/the-shire/data/config/Geyser-Fabric/extensions/MCXboxBroadcastExtension.jar
        install -D -m 0644 -o minecraft -g minecraft ${geyserJar} \
          ${dataRoot}/the-shire/data/mods/Geyser-Fabric-splitscreen.jar
      '';
  })
  (lib.mkIf cfg.hungerGames {
    geyser-splitscreen-paper = buildGeyser {
      state = "geyser-splitscreen-paper";
      jar = geyserPaperJar;
      project = "spigot";
      output = "bootstrap/spigot/build/libs/Geyser-Spigot.jar";
    };
    podman-hunger-games.wants = [ "geyser-splitscreen-paper.service" ];
    podman-hunger-games.after = [ "geyser-splitscreen-paper.service" ];
    podman-hunger-games.preStart = ''
      data=${dataRoot}/hunger-games/data
      for file in $(cd ${hungerGamesConfigs} && find -L . -type f); do
        [ -f "$data/plugins/$file" ] || install -D -m 0644 -o minecraft -g minecraft "${hungerGamesConfigs}/$file" "$data/plugins/$file"
      done
      chown -R minecraft:minecraft "$data/plugins"
      install -m 0644 -o minecraft -g minecraft ${geyserPaperJar} "$data/plugins/Geyser-Spigot.jar"
      install -m 0644 -o minecraft -g minecraft ${floodgatePaper} "$data/plugins/floodgate-spigot.jar"
      install -m 0644 -o minecraft -g minecraft ${xboxBroadcast} "$data/plugins/Geyser-Spigot/extensions/MCXboxBroadcastExtension.jar"
      # Whoever may join the Shire may join the Games, as well as anyone added to the Games alone.
      shire=${dataRoot}/the-shire/data/whitelist.json
      [ -s "$data/whitelist.json" ] || install -m 0644 -o minecraft -g minecraft "$shire" "$data/whitelist.json"
      merged=$(${pkgs.jq}/bin/jq -s 'add | unique_by(.uuid)' "$shire" "$data/whitelist.json")
      printf '%s\n' "$merged" > "$data/whitelist.json"
    '';
  })
  ];

  systemd.tmpfiles.rules = map (n: "d ${dataRoot}/${n}/data 0770 minecraft minecraft -") names;

  networking.firewall.allowedTCPPorts = lib.optionals cfg.public [ cfg.rexburgPort 25566 19132 19133 ]
    ++ lib.optionals cfg.shire [ 25567 19134 ]
    ++ lib.optionals cfg.hungerGames [ 25569 19135 ];
  networking.firewall.allowedUDPPorts = lib.optionals cfg.public [ 19132 19133 24454 ]
    ++ lib.optionals cfg.shire [ 19134 24455 ]
    ++ lib.optionals cfg.hungerGames [ 19135 24457 ];
  };
}
