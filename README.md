# maki-memory

Persistent memory for maki. The plugin gives the agent a `memory` tool, adds
relevant memories to user messages, and can learn durable facts from a
conversation in the background.

Memories live in a local JSONL store managed by the companion `maki-memory`
binary. The binary ranks memories, reinforces them, and can decay them. The
plugin decides when to read and write.

## Features

- **Memory tool**: the agent can recall, remember, forget, mark a memory
  stale, list, and inspect statistics without asking the user to repeat prior
  decisions.
- **Automatic recall**: relevant memories are appended to user messages
  before the model sees them, each with its memory id. Enabled by default.
- **Background learning**: after a turn or a compaction, a weak-tier subagent
  reads the recent transcript and proposes observations and memory changes.
  The store validates and applies them atomically. Disabled by default.
- **Project scope**: the plugin finds the repository root from markers such as
  `.git`, `package.json`, and `Cargo.toml`, so project conventions stay with
  the project.
- **Workflow suggestions**: after a run of tool calls, the plugin can suggest a
  learned workflow that fits the current activity.

## Requirements

- maki with plugin support.
- The `maki-memory` binary, built with Rust 1.75 or newer. Put it on `PATH` or
  set `MAKI_MEMORY_BIN`. The plugin does not start without it.

## Install

1. Build and install the store binary from its repository:

   ```sh
   cd /path/to/maki-memory
   cargo build --release
   install -m 755 target/release/maki-memory ~/.local/bin/
   ```

2. Install the plugin using one of the methods below.

   **As a maki package.** Add the source to `~/.config/maki/init.lua`, before
   `maki.setup()`:

   ```lua
   maki.pack.add({ "https://github.com/NicolasChagnet/maki-memory-plugin" })
   ```

   Restart maki. It asks once to install the package, then once to approve the
   permissions in `plugin.toml`. The entry point calls `setup()` with defaults.

   To pass options, use a custom loader. This replaces the default entry point:

   ```lua
   maki.pack.add({
     {
       src = "https://github.com/NicolasChagnet/maki-memory-plugin",
       data = { auto_learn = true },
     },
   }, {
     load = function(package)
       require("maki_memory").setup(package.spec.data)
     end,
   })
   ```

   Update with `/packupdate maki-memory-plugin`. To remove it, delete the
   `maki.pack.add` line, run `/reload`, then `/packdel maki-memory-plugin`.

   **As a cloned package.** Clone the repository into a manual package
   directory:

   ```sh
   git clone https://github.com/NicolasChagnet/maki-memory-plugin.git \
     ~/.local/share/maki/site/pack/local/start/maki-memory-plugin
   ```

   Use any group name except `core`. Maki loads the package at startup and
   grants the permissions its `plugin.toml` requests. Update it with
   `git pull`, and remove it by deleting the directory.

   For a local checkout, clone it anywhere and symlink it into the same
   directory:

   ```sh
   git clone https://github.com/NicolasChagnet/maki-memory-plugin.git \
     ~/src/maki-memory-plugin
   ln -s ~/src/maki-memory-plugin \
     ~/.local/share/maki/site/pack/local/start/maki-memory-plugin
   ```

   Maki loads the checkout directly, so edits appear after `/reload`.

3. Restart maki.

The plugin creates the store on first load. If setup fails, the reason appears
in the maki log and in a notification.

## Repository layout

```text
plugin/init.lua        package entry point; calls setup()
plugin.toml            permissions the package requests
lua/maki_memory/       plugin modules
```

## Configuration

The package entry point calls `setup()` with defaults. To pass options, use
the custom pack loader shown in Install and call `setup()` there:

```lua
require("maki_memory").setup({
  auto_recall = true,
  auto_learn = false,
  workflow_suggest = true,
  recall_limit = 8,
  learning_model_tier = "weak",
})
```

You can also write them to a JSON file at
`$XDG_CONFIG_HOME/maki-memory/config.json` or
`~/.config/maki-memory/config.json`, or at the path named by
`MAKI_MEMORY_CONFIG`. Options passed to `setup()` override the file.

| Option | Default | Description |
| --- | --- | --- |
| `auto_recall` | `true` | Append recalled memories to each user message. |
| `auto_learn` | `false` | Learn from transcripts after a turn or compaction. |
| `workflow_suggest` | `true` | Suggest workflows after repeated tool calls. |
| `workflow_threshold` | `10` | Tool calls before a workflow suggestion is considered. |
| `recall_limit` | `8` | Maximum memories in one recall. |
| `recall_max_chars` | `2200` | Maximum characters of recall context. |
| `learning_model` | `nil` | Exact model spec for learning. Overrides the tier. |
| `learning_model_tier` | `"weak"` | Model tier used when `learning_model` is unset. |
| `learning_max_messages` | `60` | Messages read per learning pass. |
| `learning_max_chars` | `16000` | Transcript characters read per learning pass. |
| `learning_cooldown_seconds` | `60` | Minimum time between failed learning attempts. |
| `data_dir` | see below | Store directory. When unset, uses `$MAKI_MEMORY_DIR`, then the XDG data directory. |
| `binary` | see below | Path to the `maki-memory` executable. When unset, uses `$MAKI_MEMORY_BIN`, then `maki-memory` on `PATH`. |

### Environment variables

| Variable | Purpose |
| --- | --- |
| `MAKI_MEMORY_BIN` | Path to the `maki-memory` binary. Used when `binary` is unset. |
| `MAKI_MEMORY_DIR` | Store directory. Used when `data_dir` is unset. |
| `MAKI_MEMORY_CONFIG` | Path to the JSON config file. |
| `MAKI_MEMORY_LEARNING_MODEL` | Override the model spec used for learning. |

The default store directory is `$XDG_DATA_HOME/maki-memory`, or
`~/.local/share/maki-memory` when `XDG_DATA_HOME` is unset.

## Memory tool

The agent calls the `memory` tool with one of these actions:

| Action | Description |
| --- | --- |
| `recall` | Rank active memories against a query. |
| `remember` | Store one self-contained statement. |
| `forget` | Archive a memory by id, or by query when the match is clear. |
| `stale` | Archive a memory shown in the advisory context when current evidence contradicts it. |
| `list` | List memories, optionally filtered by status, type, scope, or query. |
| `stats` | Show memory counts and the store location. |

A memory has a type (`fact`, `convention`, `habit`, `decision`, `workflow`,
`episode`, `hypothesis`) and a scope (`user`, `project`, `repository`,
`session`). Conventions, decisions, and workflows default to project scope.
Episodes default to session scope. Other memories default to user scope.

The advisory context shows an id for each memory. When one is outdated or wrong,
the agent calls the tool with `action = "stale"` and that id. The memory is
archived: it stops appearing in recall but remains in the store for inspection.

Memories also carry a confidence and a strength. Storing the same memory again
reinforces it. The store can apply decay, which weakens unused memories,
marks them dormant, and archives the oldest dormant ones. The plugin does not
schedule decay; run `maki-memory --dir <store> decay` to apply it. Archived
memories remain in the store and can be inspected, but recall ignores them.

## Commands

| Command | Description |
| --- | --- |
| `/memory` | List active memories. |
| `/memory list [status]` | List memories by status. |
| `/memory search <text>` | Rank memories against text. |
| `/memory show <id>` | Show one memory. |
| `/memory forget <id>` | Archive one memory. |
| `/memory stats` | Show memory counts. |
| `/memory workflows` | List learned workflows. |
| `/memory learn` | Run a learning pass for this session. |
| `/memory dir` | Print the store directory. |
| `/memory edit` | Open `memories.jsonl` in `$EDITOR`. |
| `/memory help` | Show command help. |

## Data

The store defaults to `~/.local/share/maki-memory` and contains:

```
state.json          counters and session state
memories.jsonl      one memory per line
observations.jsonl  evidence linked to memories
journal.jsonl       append-only change log
workflows/          learned workflow files
.lock               process lock for writes
tmp/                scratch space for atomic writes
```

The store is local and the `maki-memory` binary makes no network requests.
Recall and storage happen on your machine, but recalled memories become part
of the prompt and are sent to your model provider like the rest of the
conversation. Background learning also sends a bounded excerpt of the current
session to the learning model, when `auto_learn` is enabled or when you run
`/memory learn`.

You can read the JSONL files directly, but let the binary write them.

## License

MIT. See [LICENSE.md](LICENSE.md).
