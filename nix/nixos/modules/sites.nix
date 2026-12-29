{ config, pkgs, lib, inputs, ... }:

let
  nodejs = pkgs.nodejs_22;
  siteUsers = [ "portfolio" "weisssolutions" "pmgforrms" "rachelportfolio" "lunchninja" "vault" "rubrix" "mikaelmc" "asher" "parlance" "orbit" "corpus" "sitecompare" "tally" "bcresources" "askpip" "chronk" ];

  buildTools = with pkgs; [ git openssh elixir_1_19 nodejs pnpm coreutils bash gnused gawk gnutar gzip curl gnumake gcc ];
  # The nix-store sudo is not setuid; only the wrapper works.
  sudo = "/run/wrappers/bin/sudo";

  # A compromised site stays inside its own folder instead of reaching the rest of the box.
  # No MemoryDenyWriteExecute: the BEAM, Node and Bun JITs write executable memory.
  sandbox = name: {
    ProtectSystem = "strict";
    ReadWritePaths = [ "/opt/${name}" ];
    ProtectHome = true;
    # ProtectHome covers /home, but homes on these hosts live under /Users.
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
    RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" "AF_NETLINK" ];
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    SystemCallErrorNumber = "EPERM";
    UMask = "0077";
    # One site exhausting memory restarts only that site instead of starving the box.
    MemoryMax = "1G";
  };

  mkService = name: attrs: lib.recursiveUpdate {
    description = name;
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    path = buildTools;
    serviceConfig = {
      Type = "simple";
      User = name;
      Group = name;
      WorkingDirectory = "/opt/${name}";
      Restart = "on-failure";
      RestartSec = 5;
    } // sandbox name;
  } attrs;

  # Nothing connects to these nodes, and distribution listens on every interface.
  noDistribution = { RELEASE_DISTRIBUTION = "none"; };

  phoenix = name: release: mkService name {
    environment = noDistribution;
    serviceConfig = {
      EnvironmentFile = "/etc/${name}/env";
      ExecStart = "/opt/${name}/_build/prod/rel/${release}/bin/${release} start";
    };
  };

  static = name: port: mkService name {
    serviceConfig.ExecStart = "${nodejs}/bin/node ${pkgs.serve}/lib/node_modules/serve/build/main.js dist -l ${toString port}";
  };

  deployPhoenix = pkgs.writeShellApplication {
    name = "deploy-phoenix";
    runtimeInputs = buildTools ++ [ pkgs.systemd ];
    text = ''
      site_user=$1 dir=$2 service=$3 env_file=$4 run_migrate=$5
      echo "Deploying $service..."
      ${sudo} -u "$site_user" env PATH="$PATH" bash -c "
        set -e
        cd $dir
        git pull origin main
        set -a && source $env_file && set +a
        MIX_ENV=prod mix deps.get
        MIX_ENV=prod mix compile
        MIX_ENV=prod mix assets.deploy
        MIX_ENV=prod mix release --overwrite
      "
      if [ "$run_migrate" = "true" ]; then
        ${sudo} -u "$site_user" env PATH="$PATH" bash -c "
          set -e
          cd $dir
          set -a && source $env_file && set +a
          MIX_ENV=prod mix ecto.migrate
        "
      fi
      systemctl restart "$service"
      echo "Deployed $service"
    '';
  };

  deployNode = pkgs.writeShellApplication {
    name = "deploy-node";
    runtimeInputs = buildTools ++ [ pkgs.systemd ];
    text = ''
      site_user=$1 dir=$2 service=$3
      echo "Deploying $service..."
      ${sudo} -u "$site_user" env PATH="$PATH" bash -c "
        set -e
        cd $dir
        git fetch origin main
        git reset --hard origin/main
        if [ -f pnpm-lock.yaml ]; then pnpm install --frozen-lockfile && pnpm run build
        elif [ -f package-lock.json ]; then npm ci && npm run build
        else npm install && npm run build
        fi
      "
      systemctl restart "$service"
      echo "Deployed $service"
    '';
  };
  deployBun = pkgs.writeShellApplication {
    name = "deploy-bun";
    runtimeInputs = buildTools ++ [ pkgs.bun pkgs.systemd ];
    text = ''
      site_user=$1 dir=$2 service=$3
      echo "Deploying $service..."
      ${sudo} -u "$site_user" env PATH="$PATH" bash -c "
        set -e
        cd $dir
        git fetch origin main
        git reset --hard origin/main
        bun install --frozen-lockfile
        bun run build
      "
      systemctl restart "$service"
      echo "Deployed $service"
    '';
  };
  deployStatic = pkgs.writeShellApplication {
    name = "deploy-static";
    runtimeInputs = buildTools;
    text = ''
      site_user=$1 dir=$2
      echo "Deploying $dir..."
      ${sudo} -u "$site_user" env PATH="$PATH" bash -c "
        set -e
        cd $dir
        git fetch origin main
        git reset --hard origin/main
      "
      echo "Deployed $dir"
    '';
  };
  # Most pushes to Tally change the apps. Only server changes restart the server.
  deployTally = pkgs.writeShellApplication {
    name = "deploy-tally";
    runtimeInputs = buildTools ++ [ pkgs.go pkgs.systemd pkgs.util-linux ];
    # The build expands its variables as the tally user, inside single quotes.
    excludeShellChecks = [ "SC2016" ];
    text = ''
      exec 9>/tmp/deploy-tally.lock
      flock 9

      as_tally() { ${sudo} -u tally env PATH="$PATH" HOME=/opt/tally bash -c "set -e; cd /opt/tally; $1"; }

      as_tally "[ -d repo ] || git clone https://github.com/mikaelweiss/tally repo
        cd repo && git fetch origin main && git reset --hard origin/main"
      server=$(as_tally "git -C repo rev-parse HEAD:server")
      if [ "$server" = "$(as_tally "cat .deployed 2>/dev/null || true")" ]; then
        echo "tally: server unchanged"
        exit 0
      fi

      echo "Deploying tally..."
      as_tally '
        cd repo/server
        CGO_ENABLED=0 go build -trimpath \
          -ldflags "-s -w -X main.version=$(git rev-parse --short HEAD)" \
          -o /opt/tally/tally-server.new ./cmd/tally-server
        mv /opt/tally/tally-server.new /opt/tally/tally-server
      '
      systemctl restart tally
      as_tally "echo $server > .deployed"
      echo "Deployed tally"
    '';
  };
  # The site and API live in the corpus repo's web folder and serve the latest
  # data release, so they deploy on new releases as well as pushes. Pushes that
  # leave web/ alone keep the running app and its caches.
  deployCorpus = pkgs.writeShellApplication {
    name = "deploy-corpus";
    runtimeInputs = buildTools ++ (with pkgs; [ systemd jq util-linux ]);
    # The purge expands the secrets as the corpus user, inside single quotes.
    excludeShellChecks = [ "SC2016" ];
    text = ''
      exec 9>/tmp/deploy-corpus.lock
      flock 9

      as_corpus() { ${sudo} -u corpus env PATH="$PATH" bash -c "set -e; cd /opt/corpus; $1"; }

      as_corpus "git fetch origin main && git reset --hard origin/main"
      web=$(as_corpus "git rev-parse HEAD:web")
      tag=$(curl --fail --silent --show-error \
        https://api.github.com/repos/mikaelweiss/standard-works-corpus/releases/latest | jq -r .tag_name)

      if [ "$web $tag" = "$(as_corpus "cat .deployed 2>/dev/null || true")" ]; then
        echo "corpus: web and data unchanged"
        exit 0
      fi

      echo "Deploying corpus..."
      as_corpus "
        cd web
        set -a && source /etc/corpus/env && set +a
        export MIX_ENV=prod
        mix deps.get
        mix corpus.install
        mix compile
        mix assets.deploy
        mix release --overwrite
      "
      systemctl restart corpus
      as_corpus '
        set -a && source /etc/corpus/env && set +a
        curl --fail --silent --show-error -X POST \
          "https://api.cloudflare.com/client/v4/zones/$CLOUDFLARE_ZONE_ID/purge_cache" \
          -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
          -H "Content-Type: application/json" \
          --data "{\"hosts\": [\"$PHX_HOST\", \"api.$PHX_HOST\"]}"
      '
      as_corpus "echo \"$web \$(readlink web/data/current)\" > .deployed"
      echo "Deployed corpus"
    '';
  };
  hookRule = ''
    {
      "and": [
        { "match": { "type": "payload-hmac-sha256", "secret": "@SECRET@",
                     "parameter": { "source": "header", "name": "X-Hub-Signature-256" } } },
        { "match": { "type": "value", "value": "refs/heads/main",
                     "parameter": { "source": "payload", "name": "ref" } } }
      ]
    }
  '';
  hook = id: command: args: {
    inherit id;
    execute-command = command;
    command-working-directory = "/opt/deploy";
    pass-arguments-to-command = map (a: { source = "string"; name = a; }) args;
    trigger-rule = builtins.fromJSON hookRule;
  };
  phoenixHook = name: migrate:
    hook name "${deployPhoenix}/bin/deploy-phoenix" [ name "/opt/${name}" name "/etc/${name}/env" migrate ];
  nodeHook = name: nodeHookIn name "/opt/${name}";
  nodeHookIn = name: dir:
    hook name "${deployNode}/bin/deploy-node" [ name dir name ];
  bunHook = name:
    hook name "${deployBun}/bin/deploy-bun" [ name "/opt/${name}" name ];
  staticHook = name:
    hook name "${deployStatic}/bin/deploy-static" [ name "/opt/${name}" ];
  corpusHook = hook "corpus" "${deployCorpus}/bin/deploy-corpus" [] // {
    trigger-rule = builtins.fromJSON ''
      {
        "and": [
          { "match": { "type": "payload-hmac-sha256", "secret": "@SECRET@",
                       "parameter": { "source": "header", "name": "X-Hub-Signature-256" } } },
          { "or": [
            { "match": { "type": "value", "value": "refs/heads/main",
                         "parameter": { "source": "payload", "name": "ref" } } },
            { "match": { "type": "value", "value": "published",
                         "parameter": { "source": "payload", "name": "action" } } }
          ] }
        ]
      }
    '';
  };
  hooksTemplate = pkgs.writeText "hooks.json" (builtins.toJSON [
    (phoenixHook "portfolio" "true")
    (phoenixHook "weisssolutions" "false")
    (phoenixHook "lunchninja" "false")
    (phoenixHook "asher" "true")
    (phoenixHook "sitecompare" "true")
    (phoenixHook "bcresources" "false")
    (nodeHook "pmgforrms")
    (nodeHook "rachelportfolio")
    (nodeHook "vault")
    (nodeHook "rubrix")
    (nodeHookIn "askpip" "/opt/askpip/marketing")
    (staticHook "mikaelmc")
    (staticHook "orbit")
    (staticHook "chronk")
    (bunHook "parlance")
    (hook "tally" "${deployTally}/bin/deploy-tally" [])
    corpusHook
  ]);
in
{
  imports = [ ./dmz.nix ];

  users.users = lib.genAttrs siteUsers (name: {
    isSystemUser = true;
    group = name;
    home = "/opt/${name}";
    createHome = true;
  }) // {
    deploy = {
      isSystemUser = true;
      group = "deploy";
      home = "/opt/deploy";
    };
  };
  users.groups = lib.genAttrs (siteUsers ++ [ "deploy" ]) (_: {});
  dmz.users = siteUsers ++ [ "deploy" ];

  # The webhook is reachable from the internet, so it runs as deploy, which
  # may only build as a site user and restart site services.
  security.sudo.extraRules = [{
    users = [ "deploy" ];
    runAs = lib.concatStringsSep "," siteUsers;
    commands = [{ command = "ALL"; options = [ "NOPASSWD" ]; }];
  }];
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function (action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" && subject.user == "deploy"
          && ${builtins.toJSON (map (n: "${n}.service") siteUsers)}.indexOf(action.lookup("unit")) >= 0
          && action.lookup("verb") == "restart") {
        return polkit.Result.YES;
      }
    });
  '';

  # Password logins only reach each app's own database, so one site's
  # process cannot guess its way into another's.
  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_18;
    authentication = lib.mkForce ''
      local all       postgres            peer map=postgres
      local all       all                 peer
      host  asher     asher     127.0.0.1/32 scram-sha-256
      host  asher     asher     ::1/128      scram-sha-256
      host  portfolio portfolio 127.0.0.1/32 scram-sha-256
      host  portfolio portfolio ::1/128      scram-sha-256
      host  sitecompare sitecompare 127.0.0.1/32 scram-sha-256
      host  sitecompare sitecompare ::1/128      scram-sha-256
    '';
  };

  systemd.services = {
    portfolio = lib.recursiveUpdate (phoenix "portfolio" "portfolio_template") {
      after = [ "network.target" "postgresql.service" ];
      requires = [ "postgresql.service" ];
    };
    weisssolutions = phoenix "weisssolutions" "weisssolutions";
    lunchninja = phoenix "lunchninja" "lunch_ninja";
    bcresources = phoenix "bcresources" "bc_resources";
    asher = lib.recursiveUpdate (phoenix "asher" "asher") {
      after = [ "network.target" "postgresql.service" ];
      requires = [ "postgresql.service" ];
    };
    sitecompare = lib.recursiveUpdate (phoenix "sitecompare" "site_compare") {
      after = [ "network.target" "postgresql.service" ];
      requires = [ "postgresql.service" ];
      environment = {
        DATA_DIR = "/var/lib/sitecompare";
        CHROMIUM_PATH = "${pkgs.chromium}/bin/chromium";
        HOME = "/tmp";
        XDG_CONFIG_HOME = "/tmp/.config";
        XDG_CACHE_HOME = "/tmp/.cache";
      };
      serviceConfig = {
        StateDirectory = "sitecompare";
        StateDirectoryMode = "0700";
        MemoryMax = "2G";
      };
    };

    pmgforrms = mkService "pmgforrms" {
      environment = { NODE_ENV = "production"; PORT = "4003"; };
      serviceConfig.ExecStart = "${nodejs}/bin/node build/index.js";
    };

    rachelportfolio = static "rachelportfolio" 4004;
    rubrix = static "rubrix" 4007;
    # The marketing site lives inside the extension's repo.
    askpip = lib.recursiveUpdate (static "askpip" 4019) {
      serviceConfig.WorkingDirectory = "/opt/askpip/marketing";
    };

    vault = mkService "vault" {
      serviceConfig.ExecStart = "${pkgs.static-web-server}/bin/static-web-server --port 4006 --root /opt/vault/dist --page404 /opt/vault/dist/404/index.html --ignore-hidden-files=true";
    };

    mikaelmc = mkService "mikaelmc" {
      serviceConfig.ExecStart = "${pkgs.static-web-server}/bin/static-web-server --port 4008 --root /opt/mikaelmc --ignore-hidden-files=true";
    };

    corpus = mkService "corpus" {
      environment = noDistribution;
      serviceConfig = {
        EnvironmentFile = "/etc/corpus/env";
        ExecStart = "/opt/corpus/web/_build/prod/rel/corpus/bin/corpus start";
        MemoryMax = "2G";
      };
    };

    orbit = mkService "orbit" {
      serviceConfig.ExecStart = "${pkgs.static-web-server}/bin/static-web-server --port 4011 --root /opt/orbit/site/public";
    };

    chronk = mkService "chronk" {
      serviceConfig.ExecStart = "${pkgs.static-web-server}/bin/static-web-server --port 4020 --root /opt/chronk/site";
    };

    parlance = mkService "parlance" {
      environment = {
        NODE_ENV = "production";
        PORT = "4010";
        DATABASE_PATH = "/var/lib/parlance/parlance.db";
        REPO_CACHE_DIR = "/var/cache/parlance/repos";
      };
      serviceConfig = {
        EnvironmentFile = "/etc/parlance/env";
        StateDirectory = "parlance";
        StateDirectoryMode = "0700";
        CacheDirectory = "parlance";
        CacheDirectoryMode = "0700";
        ExecStart = "${pkgs.bun}/bin/bun server/index.ts";
      };
    };

    parlance-backup = mkService "parlance" {
      description = "parlance nightly database copy";
      after = [ "network.target" "parlance.service" ];
      partOf = [ "parlance.service" ];
      environment = { DATABASE_PATH = "/var/lib/parlance/parlance.db"; BACKUP_DIR = "/var/lib/parlance/backups"; };
      serviceConfig = {
        StateDirectory = "parlance";
        StateDirectoryMode = "0700";
        ExecStart = "${pkgs.bun}/bin/bun scripts/backup.ts";
      };
    };

    tally = mkService "tally" {
      serviceConfig = {
        EnvironmentFile = "/etc/tally/env";
        StateDirectory = "tally";
        StateDirectoryMode = "0700";
        ExecStart = "/opt/tally/tally-server --mode=cloud --addr=127.0.0.1:4017 --db=/var/lib/tally/tally.sqlite";
      };
    };

    webhook = {
      description = "GitHub webhook deploy receiver";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      path = [ deployPhoenix deployNode deployBun deployCorpus deployTally ];
      preStart = ''
        secret=$(cat "$CREDENTIALS_DIRECTORY/secret")
        sed "s|@SECRET@|$secret|g" ${hooksTemplate} > /run/webhook/hooks.json
      '';
      serviceConfig = {
        User = "deploy";
        LoadCredential = "secret:/etc/webhook/secret";
        PrivateTmp = true;
        RuntimeDirectory = "webhook";
        RuntimeDirectoryMode = "0700";
        WorkingDirectory = "/opt/deploy";
        ExecStart = "${pkgs.webhook}/bin/webhook -hooks /run/webhook/hooks.json -port 9000 -verbose";
        Restart = "on-failure";
      };
    };
  };

  systemd.tmpfiles.rules = [ "d /opt/deploy 0755 deploy deploy -" ];

  environment.systemPackages = [ deployPhoenix deployNode deployBun deployStatic deployCorpus deployTally pkgs.elixir_1_19 nodejs pkgs.bun ];
}
