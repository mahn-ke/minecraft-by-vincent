# Mods and what they replace

Checked on 2027-01-01 against Minecraft 26.4.1, using the plugin folders of the old servers.

| Mod | What it does | Old plugin | On the latest server (26.2) |
|---|---|---|---|
| Fabric API, Fabric Language Kotlin, Polymer | Libraries other mods need | | |
| LuckPerms | Permissions and groups; `rcon-by-vincent` needs it | LuckPerms | yes |
| Ledger | Logs block changes and rolls back griefing | CoreProtect | no, last on 26.1.2 |
| Universal Graves | Keeps your items in a grave when you die | GravesX, Graves | yes |
| Sleep | One sleeping player skips the night | OnePlayerSleep | yes |
| Simple Discord Link (with CraterLib) | Links game chat and Discord, with joins and leaves in their own channel; off until its secret exists | DiscordSRV | yes |
| WorldEdit (beta) | Edits large areas at once | WorldEdit | yes |
| InvView | Lets admins view player inventories | InvSee++ | yes |
| Leaves Us In Peace | Leaves decay faster after felling a tree | fast-leaf-decay | yes |
| BlueMap | 3D web map on port 8100 | BlueMap | yes |
| JourneyMap | Gives each world an ID, so players' JourneyMap keeps a separate map per world; players don't need it | | |
| Geyser (beta) | Lets Bedrock players join | Geyser | yes |
| Chunky | Generates chunks in advance | Chunky | no, last on 1.21.10 |
| HuskHomes (alpha) | Homes, warps and teleports | Nucleus (Galacticraft) | no |
| spark | Performance profiling | spark | built into Paper |

## Missing on Fabric 26.4.1

| What is missing | Old plugin | On Paper 26.3 |
|---|---|---|
| Skills that level up, with stats and abilities | AuraSkills | available |
| Protected regions with rules, such as no building or no PvP at spawn | WorldGuard | available |
| Keeping chosen chunks loaded with nobody nearby (the built-in `/forceload` does this) | KeepChunks, last on 1.21.10 | not found |
| Kits and moderation tools | Nucleus (Galacticraft) | EssentialsX |

Vault only connects plugins to each other, so Fabric does not need it.

## Old servers

`minecraft-1.20.2`, `-1.20.4`, `-1.21`, `-1.21-db2024`, `-1.21.10-2025`, `-26.1.2-2026` and `-26.2.0-2026` (the latest) are archived. All ran Paper with a 2 GB heap.
