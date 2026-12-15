#!/usr/bin/env bash
# Starts a throwaway copy of the Shire's mod set and joins it with unmodded Java clients, on the server's version
# and on the newest Minecraft release, and with a Bedrock client.
# Usage on sparrow: sudo ./run.sh [jar...]
# The jars replace the Shire's hand-installed ones (Geyser, Requisition, No Villager Pickup), to test new builds.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
nix_file=$here/../../../nix/nixos/modules/minecraft.nix
shire=/var/lib/minecraft/the-shire/data
name=shire-join-test
work=$(mktemp -d /tmp/shire-join-test.XXXXXX)

cleanup() {
  podman rm -f "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

version=$(grep -o '^  version = "[^"]*"' "$nix_file" | cut -d'"' -f2)
projects=$(awk '/^    the-shire = \{/,/^    \};/' "$nix_file" | grep -o 'MODRINTH_PROJECTS = "[^"]*"' | cut -d'"' -f2)

if [ $# -eq 0 ]; then
  set -- "$shire"/mods/Geyser-Fabric-splitscreen.jar "$shire"/mods/requisition-*.jar "$shire"/mods/no-villager-pickup-*.jar
fi
mkdir -p "$work/data/mods" "$work/client"
cp "$@" "$work/data/mods/"
chown -R 1000:1000 "$work/data"

starts() { podman logs "$name" 2>&1 | grep -c 'Run /geyser help' || true; }

wait_for_start() {
  for _ in $(seq 1 100); do
    [ "$(starts)" -gt "$1" ] && return
    if [ "$(podman inspect -f '{{.State.Running}}' "$name")" != true ]; then
      podman logs --tail 30 "$name"
      exit 1
    fi
    sleep 3
  done
  echo "The test server did not start."
  exit 1
}

# No published ports. The probes join from inside the container's network.
podman run -d --name "$name" -v "$work/data:/data" \
  -e EULA=TRUE -e TYPE=FABRIC -e MEMORY=2G -e VERSION="$version" \
  -e ONLINE_MODE=FALSE -e ENFORCE_SECURE_PROFILE=false \
  -e MODRINTH_PROJECTS="$projects" -e MODRINTH_ALLOWED_VERSION_TYPE=beta \
  docker.io/itzg/minecraft-server:java25 >/dev/null
wait_for_start 0

# The Shire's Geyser takes Bedrock players over NetherNet, which needs signaling this test cannot do.
# RakNet reaches the same Java login, where a mod that breaks joining kicks the player.
geyser_config=$work/data/config/Geyser-Fabric/config.yml
sed -i 's/^  transport: .*/  transport: both/; s/^  webrtc-port: 0/  webrtc-port: 19140/; s/validate-bedrock-login: true/validate-bedrock-login: false/' "$geyser_config"
podman restart "$name" >/dev/null
wait_for_start 1

# Packet IDs and the protocol number come from the server jar, so the Java probe follows each Minecraft version.
podman exec "$name" sh -c 'cd /tmp && java -cp "/data/versions/'"$version"'/server-'"$version"'.jar:$(find /data/libraries -name "*.jar" | grep -v -i -E "fabric|mixin|asm|geyser" | tr "\n" :)" net.minecraft.data.Main --reports --output /tmp/reports >/dev/null 2>&1'
podman cp "$name:/tmp/reports/reports/packets.json" "$work/client/packets.json"
protocol=$(podman exec "$name" unzip -p "/data/versions/$version/server-$version.jar" version.json | grep -o '"protocol_version": [0-9]*' | grep -o '[0-9]*$')

# A client on the newest release joins through ViaFabric. Its packet IDs come from that release's vanilla server jar.
read -r latest latest_url < <(python3 -I -c '
import json, urllib.request
get = lambda url: json.load(urllib.request.urlopen(url))
manifest = get("https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")
release = manifest["latest"]["release"]
entry = next(v for v in manifest["versions"] if v["id"] == release)
print(release, get(entry["url"])["downloads"]["server"]["url"])')
if [ "$latest" != "$version" ]; then
  mkdir -p "$work/data/latest"
  curl -sfL -o "$work/data/latest/server.jar" "$latest_url"
  chown -R 1000:1000 "$work/data/latest"
  podman exec "$name" sh -c 'cd /data/latest && java -DbundlerMainClass=net.minecraft.data.Main -jar server.jar --reports --output /tmp/latest-reports >/dev/null 2>&1'
  podman cp "$name:/tmp/latest-reports/reports/packets.json" "$work/client/latest-packets.json"
  latest_protocol=$(unzip -p "$work/data/latest/server.jar" version.json | grep -o '"protocol_version": [0-9]*' | grep -o '[0-9]*$')
fi

node=$(nix build --no-link --print-out-paths nixpkgs#nodejs_24)/bin/node
cp "$here/bedrock_probe.js" "$work/client/"
(cd "$work/client" && echo '{}' > package.json \
  && nix shell nixpkgs#nodejs_24 -c npm install --silent --ignore-scripts bedrock-protocol \
  && nix shell nixpkgs#nodejs_24 nixpkgs#cmake nixpkgs#gcc nixpkgs#gnumake nixpkgs#python3 -c npm rebuild --silent raknet-native)

pid=$(podman inspect -f '{{.State.Pid}}' "$name")
failed=0
echo "Unmodded Java $version:"
nsenter -t "$pid" -n python3 -I "$here/java_probe.py" 127.0.0.1 25565 JoinTestJava "$work/client/packets.json" "$protocol" || failed=1
if [ "$latest" != "$version" ]; then
  echo "Unmodded Java $latest:"
  nsenter -t "$pid" -n python3 -I "$here/java_probe.py" 127.0.0.1 25565 JoinTestLatest "$work/client/latest-packets.json" "$latest_protocol" || failed=1
fi
echo "Bedrock:"
(cd "$work/client" && nsenter -t "$pid" -n "$node" bedrock_probe.js 127.0.0.1 19132 JoinTestBedrock) | grep RESULT || failed=1
exit $failed
