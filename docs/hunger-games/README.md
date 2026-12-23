# The Hunger Games

A Paper server on sparrow running Mikael's plugin, `~/code/minecraft/hunger-games`. It is always on, in the container `podman-hunger-games`, with its files in `/var/lib/minecraft/hunger-games/data`.

| | Port |
| --- | --- |
| Java | 25569 TCP |
| Bedrock | 19135 TCP and UDP |
| Voice chat | 24457 UDP |

Players outside the house need these forwarded to sparrow on the router.

## Whitelist

Players added here stay, and can join only this server. Every start also adds anyone on the Shire's whitelist who is missing, so removing a Shire player here only lasts until the next start, and removing someone from the Shire does not remove them here. To pick up someone added to the Shire since:

```bash
ssh sparrow 'sudo systemctl restart podman-hunger-games'
```

That ends any match, so check first with `sudo podman exec hunger-games rcon-cli list`.

## Updating the plugin

Nix does not manage the jar, like Requisition on the Shire. Bump `version` in `build.gradle.kts` only together with the file name below.

```bash
cd ~/code/minecraft/hunger-games && ./gradlew build
scp build/libs/hunger-games-1.0.0.jar sparrow:/tmp/
ssh sparrow
sudo install -m 0644 -o minecraft -g minecraft /tmp/hunger-games-1.0.0.jar /var/lib/minecraft/hunger-games/data/plugins/
sudo systemctl restart podman-hunger-games
```

## Bedrock

`geyser-splitscreen-paper` builds the Shire's patched Geyser for Paper, so split-screen guests work the same. Updating the patch as `docs/the-shire/README.md` describes updates both. Floodgate for Paper is pinned as `floodgatePaper` in `minecraft.nix`, since Modrinth only has the Fabric build.

Consoles cannot add servers, so they need a broadcaster Xbox account of their own to find this one, separate from the Shire's. The log shows the code to sign it in with:

```bash
ssh sparrow 'journalctl -u podman-hunger-games | grep microsoft.com/link | tail -1'
```

Players then add that account as a friend and join from their Friends tab.
