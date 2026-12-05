---
name: macminion
description: "Drive the MacMinion app on this Mac from the shell with the `macminion` command: list installed Elder Scrolls Online addons and pending updates, search the ESOUI catalog, install, update, ignore, or remove addons, and summarize changelogs with the configured AI. Use when the user asks about their ESO addons, ESOUI, Minion, or MacMinion."
---

# MacMinion

`macminion` runs commands in the MacMinion app, an unofficial native Mac replacement for
[Minion](https://minion.mmoui.com), the addon manager made by MMOUI for ESOUI. Changes show in its
window at once. If the app is closed, the command opens it in the background. Addons are named by their
ESOUI id: the number in `esoui.com/downloads/info<id>`.

## Rules

- Always add `--json` and read the JSON. Exit 0 is ok; otherwise read `error.code` and `error.message`,
  and do what the message says.
- Find ids with `macminion addons list --search T` (installed) or `macminion catalog search T` (ESOUI).
- `addons remove` only reports what it would move to the Trash. Show the user that report and ask
  before you run it again with `--yes`.
- Installs, updates, enable/disable, and clone-addons need `--yes` (dry-run without it). Ask before mutating
  the live AddOns folder or AddOnSettings.txt.
  unless the user asked for that change.
- `addons summarize` and `updates summarize` send changelog text to the AI provider in Settings
  (Ollama on this Mac, Claude, or OpenAI). They can take a minute on a local model.
- To try something without real data, put `APP_STORE=/tmp/macminion-test` in front of the command.

## Main commands

| Command | Does |
| --- | --- |
| `macminion status --json` | Folder, catalog age, counts of installed addons and updates |
| `macminion addons list [--status update] [--search T] --json` | Installed addons and their versions |
| `macminion catalog search T [--sort monthly] [--limit N] --json` | Find addons on ESOUI |
| `macminion addons install <id> --yes --json` | Install, update, or reinstall one addon |
| `macminion updates install --yes --json` | Update everything that has an update |
| `macminion addons summarize <id> --json` | What changed since the installed version |
| `macminion addons recommend [--refresh] --json` | Addons that would add something to what is installed |
| `macminion catalog ask "what you want" --json` | AI search of the catalog in plain words |
| `macminion addons rate <id> up\|down\|none --json` | Thumbs up or down; steers recommendations and search |
| `macminion addons versions <id> --json` / `addons install <id> --version V` | Older releases; installing one pins it |
| `macminion ai models --json` | Ollama models ranked for this Mac, with the recommended one |
| `macminion ai benchmark --json` | Measure the top three models' speed here, then recommend again |
| `macminion backups list --json` / `backups create` | Minion-format backups of SavedVariables, settings, and the addon list |
| `macminion backups restore <name> [--remove-others] --yes --json` | Restore one; reports first without `--yes`; saves the current state first |
| `macminion sv files --json` | SavedVariables files, the addon each belongs to, size, problems |
| `macminion sv tree <file> [--path 'Var["key"][1]'] --json` | One table's entries with values, names for IDs, levels, sizes |
| `macminion sv find <name or id> --json` / `sv id <id>` | Every place a character, account, item, guild, set, zone, or quest appears |
| `macminion sv problems --json` | What's wrong, one finding per cause, worst first: `tier`, `title`, `impact`, `summary`, `affected`, `action` + `targets` (`installLibraries` → `libraries install`, `update` → `addons install`, `findCharacter` → `sv find <id>` for data kept for a character no file names; clean up and restore happen in the app: `open gameFolder`), and the raw `problems` under it. `main: false` means nothing to do. `--raw` for the raw checks alone |
| `macminion sv biggest [--by characters\|accounts\|servers\|files] --json` | What takes space, largest first |
| `macminion open <page> [--addon <id>]` | Show overview, installed, updates, findMore, backups, or gameFolder |

Everything else: `macminion help`, and `macminion help <command>` for its options.
