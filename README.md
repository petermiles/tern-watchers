# tern-watchers

A [Tern](https://stencil.so/tern) plugin that puts your long-running agents in one panel: the macOS LaunchAgents that run a headless omp session, Claude Code or any script on a schedule. You see each one's state, its last run, what it spent today and its latest log line. From the same panel you can start a run, pause or resume the schedule, follow the log, or open the last run's session.

<img src="docs/panel.png" alt="The Watchers panel showing two watchers, each with state, last run, log line, spend today, schedule and Run now / Pause / Log / Session buttons" width="440">

It comes with `tern-watch`, a small CLI. The panel only renders `tern-watch ls --json` and calls `tern-watch <verb>`, so everything also works from a shell or from an agent.

## Install

```sh
tern plugin install github.com/petermiles/tern-watchers
```

Requirements:
- macOS, because watchers are LaunchAgents.
- [Bun](https://bun.sh). The plugin looks for it in mise, `~/.bun/bin` and Homebrew.
- A Tern build that has the `canvas` and widget APIs.

## Describe a watcher

Each watcher is one JSON file in `~/.config/tern-watchers/` (or in `$TERN_WATCHERS_DIR`):

```json
{
	"name": "experiences-watch",
	"title": "Experiences Watch",
	"label": "io.example.experiences-watch",
	"log": "~/Library/Logs/experiences-watch.log",
	"stateDir": "~/.local/state/experiences-watch",
	"spend": ["./bin/my-watch", "spend", "json"]
}
```

| Field | Meaning |
| --- | --- |
| `name` | The id you type: `tern-watch run exp`. A unique prefix is enough |
| `title` | The name the panel shows (defaults to `name`) |
| `label` | The LaunchAgent's label. Its plist is `~/Library/LaunchAgents/<label>.plist` |
| `log` | The file the job writes its output to |
| `stateDir` | The job's folder. `run.lock/pid` marks a run in progress, and `runs/<YYYYMMDDTHHMMSS>/` holds one folder per run (`out.txt`, and a `session/` folder of omp session `.jsonl` files) |
| `spend` | Optional. A command that prints `{"usd": 1.23, "cap": 5}` for today's spend. Without it, the spend is the sum of today's runs' omp session costs |

Paths may start with `~/`. Paths starting with `./` or `../` are resolved against the manifest's real location, so a manifest kept in a tool's own repo can be symlinked into `~/.config/tern-watchers/`.

The `stateDir` layout is a convention, not a requirement. A job without it still shows its launchd state (loaded, running, last exit code), its interval and its log line.

## Use

| Where | What |
| --- | --- |
| **Watchers: show the panel** (palette, `⌥⌘W`) | Opens the panel at the right edge of the tab |
| **Run now** | `launchctl kickstart`. Does nothing while a run is going |
| **Pause / Resume** | `launchctl bootout` / `bootstrap` of the job's plist. The plist stays on disk. Pause refuses while a run is going (`tern-watch pause <name> --force` kills that run) |
| **Log** | Opens `tern-watch logs <name> --follow` in a split |
| **Session** | Opens the last run's omp session with `omp --resume`. Nothing is sent until you type |
| Widget bar | The **Watchers** widget (add it with **Edit widgets…**) shows counts per state and today's total spend. It turns to the warning colour when a watcher is failed, capped or removed. Clicking it opens the panel |
| Toasts | A toast appears when a watcher turns failed, hits its spend cap, or loses its plist |

States: `running`, `ok`, `failed` (last exit was not 0), `capped` (spend reached `cap`), `paused` (plist present, not loaded) and `removed` (no plist, for example a watcher that uninstalled itself when its job was done).

```text
tern-watch ls [--json]
tern-watch run <name>
tern-watch pause <name> [--force]
tern-watch resume <name>
tern-watch logs <name> [--lines N] [--follow]
tern-watch last <name> [--json]
```

The panel polls every 30 seconds. Session costs are cached in `~/.cache/tern-watchers/` by file modification time, because a finished run never changes.

## License

MIT
