# ocd: OpenCode in Docker

`ocd` is a bash launcher that runs OpenCode (terminal version) in a Docker container confined to one project folder. User-facing docs (install, usage, file overview, security notes) are in [README.md](README.md); this file is for agents changing the repo.

Owner: Tim, on macOS (Apple Silicon, Docker Desktop, zsh, Ghostty). This folder is on his `PATH`, so edits to `ocd` take effect immediately. He usually talks Dutch.

## Hard requirements

Every change must keep these true:

- The container sees only the project folder (`/work`) plus the explicit mounts in `ocd` and the folders the user passes with `--mount`. Never mount the host Docker socket, `$HOME`, `~/.ssh` or the host `~/.m2` (settings.xml may hold passwords); `ocd_check_project` refuses home, its ancestors, its dot folders and symlinks to them.
- Web search goes only through the local SearXNG (`mcp.searxng`); OpenCode's `websearch` (Exa) stays denied.
- The OpenCode container joins only `ocd-internal` (`internal: true`); it reaches the internet and the host through the `proxy` service. Reading content (`--inspect`) is opt-in per session; the CA private key and the web UI password never enter the OpenCode container.
- Java works: JDK 25, Maven (prefers the project's `mvnw`), jdtls as LSP, Testcontainers via the `dind` service.
- Commit inside the container is fine; push is not possible (no SSH keys). Nothing the agent writes may run on the host: config, hooks and an in-project `core.hooksPath` of every repo in a writable folder stay read-only (`ocd_git_guard`), and repos the agent creates are checked at exit (`ocd_git_check`).
- No browser automation in the container (it would drive the real browser with all logins).

## Layout

| Path | In git | Role |
| --- | --- | --- |
| `ocd` | yes | Launcher. Helper functions (`ocd_*`) plus `main` (1 stack, 1b image, 2 project folder, 3 container config, 4 `docker run`). Sourcing it only defines the functions. |
| `test/` | yes | bats tests: `ocd.bats` (unit, no Docker), `image.bats` (against the built image), runner `test/run`. |
| `compose.yml` | yes | Stack `ocd` on networks `ocd-net` and `ocd-internal`: `proxy`, `proxy-inspect` (profile `inspect`), `searxng`, `mcp-searxng`, `dind`. |
| `proxy/egress.py`, `proxy/entrypoint` | yes | mitmproxy addon (traffic log, TLS passthrough unless `OCD_INSPECT=1`); entrypoint of the OpenCode container. Both are mounted, so a change needs no image rebuild. |
| `image/Dockerfile`, `image/mvn`, `image/ocd-editor` | yes | Image `ocd-opencode:latest`. |
| `opencode.container.json` | no | Container config, generated on first run. Not named `opencode.json`: OpenCode on the host would read that as project config in this folder. |
| `searxng/settings.yml` | no | SearXNG config with random secret key, generated on first run. |
| `~/.local/share/opencode-docker/` | no | Container state (`data`, `cache`, `m2`, `edit`, `inspect`, `skills`) and `empty`, mounted over a missing `.git`. |

The script finds its own folder via `BASH_SOURCE`, following symlinks. `~/.config/opencode-docker/` is the old location; the script copies `opencode.json` and `searxng/settings.yml` from there once if they are missing here. An `opencode.json` in this folder (the former name) is renamed to `opencode.container.json` (`ocd_rename_config`).

## Making changes

- **Image**: edit files in `image/`. `ocd` hashes them into label `ocd.hash` (`ocd_image_hash`: every file by name and content, dotfiles and subfolders included) and rebuilds on the next start when the hash differs. No version markers. With `OPENCODE_IMAGE` set to another image, that image is used as is and never rebuilt automatically. `ocd --rebuild` also pulls new stack images (`compose pull` + `up -d`), builds with `--pull --no-cache` (newest OpenCode and jdtls) and removes old untagged images with label `ocd.hash` (`ocd_remove_old_images`). Automatic rebuilds remove old images too.
- **Disk**: `ocd --prune` waits for `dind` to listen (a cold start takes a few seconds), then runs `docker system prune -af --volumes` inside it; images Testcontainers pulled are downloaded again on the next test run.
- **Stack**: edit `compose.yml`. Every start runs `docker compose up -d`, which recreates changed services. Keep project name `ocd` so the `dind-data` volume survives.
- **Container config**: `opencode.container.json` is generated once, then patched idempotently with jq in section 3 (each patch first checks with `jq -e` whether it is needed). Add new adjustments the same way; never overwrite the user's edits to that file, with one exception: the websearch deny is checked on its own and enforced even over an explicit allow (hard requirement); the last matching rule wins in OpenCode, so it must come after every rule that can match. Handle both config shapes: v1 `permission` object/string and v2 `permissions` array. Patches today: remove local MCP servers, add SearXNG, deny websearch, enable jdtls, set `autoupdate: false` when absent (self-updates land in the unpersisted `/root/.opencode`; update with `ocd --rebuild`), `share: "disabled"` when absent (no public share links), and the DCP plugin pinned in `OCD_DCP_PLUGIN` when no DCP entry exists (into `plugin` or `plugins`, whichever the config uses). npm plugins cannot be baked into the image: OpenCode installs them into `/oc/cache`, which is mounted from the state folder.
- **Project folder** (section 2, `ocd_resolve_project`, before the stack starts): a first argument that is not an option and not an existing folder is an error (no fallback to the current folder); home, its ancestors, its dot folders and symlinks to them are refused (`ocd_check_project`, resolved with `pwd -P`). Compare folders with `ocd_within` (`-ef`), not as text: macOS ignores case, so `~/Code` is `~/code`.
- **Mounts/env**: section 4. The host's `~/.config/opencode/agents` is mounted (ro); `auth.json` is copied once into the container state (`ocd_copy_host_auth`) - the host file is never mounted or written; XDG dirs point to `/oc/config`, `/oc/data`, `/oc/cache`. Git name/email come from `git -C <project> config`, so `includeIf` rules on the host apply. `ocd_set_title` puts the project folder in the terminal's title (OSC 0, shortened with `~` under the home folder) so it stays clear what is mounted at `/work`; `OPENCODE_CLI_CONFIG_CONTENT` turns the TUI's own title updates off so they do not overwrite it.
- **Extra folders** (`--mount <folder>[:ro|:rw]`, repeatable, before the project folder): `ocd_extra_mounts` checks them in section 2, before the stack starts; section 4 mounts them at `/mounts/<name>`, read-only by default. Writable ones also go through `ocd_git_guard`. `:rw` is refused for a folder that overlaps the project or lies inside `.git`, because the second path would bypass that guard. Never read mounts from a file in the project: the agent could then grant itself folders.
- **Skills** (`ocd_sync_skills`, section 4): every start mirrors the host's skills from `~/.config/opencode/skills`, `~/.claude/skills` and `~/.agents/skills` (first one with a name wins) into the state folder, mounted read-only at `/oc/config/opencode/skills`. A copy and not a mount of the originals: `~/.claude` is not shared with Docker and holds more than skills. Only `<folder>/<name>/SKILL.md` counts, so `~/.claude/skills/synced/` is left out.
- **Egress proxy**: `ocd_proxy_args` sets the proxy variables, `proxy/entrypoint` writes Java's `net.properties`, and Maven needs its own `MAVEN_OPTS`. `ocd_patch_searxng` appends `outgoing.proxies` to `searxng/settings.yml`; `OCD_SETTINGS_HASH` in `compose.yml` makes compose recreate SearXNG when that file changes. A service the agent must reach directly goes on `ocd-internal` and in the no-proxy lists (`ocd_proxy_args`, `proxy/entrypoint`). `egress.py` is read when the proxy starts: after editing it, run `docker compose -f compose.yml restart proxy`.
- **Git guard** (`ocd_git_guard`, section 4): prints Docker volume specs for the project and each writable `--mount`. Per repo (`ocd_git_repos`: any folder with `objects` and `refs`, so also nested repos, submodules, bare repos): config, `config.worktree`, hooks (created if missing, own repo only) and an in-project `core.hooksPath` read-only. Git dirs and the folders above them are mounted on themselves, because a folder that only contains mount points can be renamed and replaced. No `.git`: the empty state folder is mounted read-only in its place. A symlink is never a mount source (a planted one would expose a host file) and names with a colon or newline are skipped (they would become another mount). Git commands that write config fail in the container; that is intended.
- **Git check** (`ocd_git_check`, from the EXIT trap `ocd_cleanup`): compares with `ocd_git_snapshot` from before the session (in a temp folder that is not mounted) and renames new or changed config with keys outside the allowlist in `ocd_git_config_safe`, new hooks, a new `commondir`, and a `.git` file or link that leads into the state folder. Never add a key to the allowlist that can name a command or another config file. The state folder itself is not scanned: OpenCode's snapshot repos there use `include.path`. Known gap: repos created during a session are exposed to git on the host until it ends.
- **VS Code bridge** (section 4, only when `code` is on the host `PATH`): `EDITOR`/`VISUAL=ocd-editor` in the container. A background loop on the host watches `~/.local/share/opencode-docker/edit/<pid>/files` (mounted at `/oc/edit`), opens `<name>` with `code --wait` when `<name>.req` appears, and writes `<name>.done` and a fresh `.alive` in `edit/<pid>/host` (mounted read-only at `/oc/edit-host`). `ocd-editor` refuses to start, or gives up, when `.alive` is older than ~6 s. Because of this loop `ocd` no longer `exec`s `docker run`; the EXIT trap `ocd_cleanup` stops the loop and removes the folder, and at start `ocd_clean_stale_edit` removes folders left stale by a crash or kill -9. The host side must only ever open regular, non-symlink files in `files/` (no `.code-workspace`) and never create or touch anything there: the container controls its contents, and `touch` follows a planted symlink.

## Gotchas (learned the hard way)

- bash reads `ocd` while it runs. Do not write a changed version into the same file while a session is open: edit a copy and `mv` it into place. The `exit` after `main` limits the damage.
- RTK: `rtk init -g --opencode` always writes the plugin to `~/.config/opencode/plugins` and exits non-zero without a Claude Code hook; the Dockerfile moves `rtk.ts` to `/oc/config/opencode/plugins` (not mounted over, so it survives). The plugin is generated by the installed `rtk`, so it matches its version.
- `https://opencode.ai/install` only installs OpenCode 1, even with `--version 2.x`. OpenCode 2 needs `https://opencode.ai/v2/install`. Both install to `/root/.opencode/bin`.
- mitmproxy holds a response back until it is complete unless `flow.response.stream` is set; without it model output arrives in one piece.
- curl ignores an uppercase `HTTP_PROXY`, so both spellings are set.
- `host.docker.internal` does not resolve on `ocd-internal`; the proxy resolves it.
- `mcp-searxng` binds to 127.0.0.1 by default; it needs `MCP_HTTP_HOST=0.0.0.0` and `MCP_HTTP_ALLOWED_HOSTS` to be reachable from the OpenCode container.
- Local MCP servers from the host config (type `local` or with `command`) must be removed, not disabled: OpenCode 1 used `enabled: false`, OpenCode 2 uses `disabled`, and a half-disabled entry caused a browse warning.
- macOS tools are BSD: `sed -i ''`, `shasum`, no GNU-only flags. `touch -h` does not create a missing file on macOS (exit 0, nothing happens).
- A killed background job in the script prints "Terminated" unless it is `disown`ed.
- With `set -e`, a command whose output goes to `/dev/null` fails silently. Capture output and print it on failure (see the stack start), and check `docker info` first (`ocd_require_docker`).
- An image build takes minutes. Run long commands (`ocd --rebuild`) in a terminal the user can watch, not hidden in the background.

## Verifying

Run the tests after every change (needs `bats`, `jq`; `shellcheck` optional):

```bash
test/run          # unit tests, ~3 s, no Docker
test/run --all    # plus integration tests against ocd-opencode:latest (skipped if Docker or the image is missing)
```

Unit tests source `ocd` and call the `ocd_*` functions directly: config patching (v1 and v2 shapes, idempotence, websearch deny, autoupdate, share, JSONC left alone), host config and auth copy, project refusal (home, ancestors, dot folders, symlinks), image hash (dotfiles, subfolders), symlink resolution, git guard, git check (planted repos no longer run anything, ordinary clones untouched), terminal title, egress proxy (arguments, SearXNG patch, traffic summary, `--inspect`), stale bridge-folder cleanup, extra mounts, and the editor bridge with a fake `code` (including the symlink refusals). Some run the whole script with a fake `docker` that only logs calls: `--prune` (incl. waiting for a cold `dind`), `--stop`, `--rebuild`, Docker not running, stack start failing, missing project folder. Integration tests check the image contents, the `mvn` wrapper, the proxy entrypoint (Java proxy, CA trust), the git guard and an editor round trip through a real container. New logic in `ocd` goes into an `ocd_*` function with a test; `main` only wires them together.

Inside an `ocd` session on this repo, `test/run --all` works too: the image has `bats`, `jq`, `shellcheck` and the Docker CLI (talks to `dind` via `DOCKER_HOST`). `test/run` detects that (`/ocd-shared` + `DOCKER_HOST=tcp://dind:*`), puts `TMPDIR` in `/ocd-shared` and builds `ocd-opencode:latest` inside dind when missing or outdated.

Bind mounts from the OpenCode container into dind only work for paths under `/ocd-shared` (volume `ocd-shared`, mounted at the same path in both). `/work` does not exist in dind; this is also why Testcontainers file binds from the project fail (open item).

Also cheap: `docker compose -f compose.yml config --quiet`.

A real `ocd` start is interactive and restarts changed stack services; leave it to the user unless asked.

## Conventions

- Everything in English: docs, comments and messages in scripts.
- Branch `main`, remote `origin` on GitHub. Never push: Tim pushes himself.
- Commit messages: no `Co-Authored-By` trailer.

## Status and open items

- Works: image build (OpenCode v2.6.0, 2026-12-17), SearXNG via MCP (Connected), a real `ocd` start after moving the config into the repo.
- Docker Desktop file sharing is restricted (no `/Users`); `~/code`, `~/jumbo` and `~/Documents/Projects` are shared. A project elsewhere fails with "mounts denied".
- VS Code bridge: covered by tests with a fake `code`. Not yet tried from inside OpenCode with real VS Code.
- Not tested: jdtls in the container (including its own Maven downloads through the proxy), Testcontainers via dind.
- `dind` bypasses the egress proxy (direct internet for image pulls and the containers in it). Closing that gap is open.
- To confirm: the browse warning is gone now that local MCP servers are removed.
- Slow first response is normal: Ollama loading a model, or jdtls indexing.
- To discuss: IntelliJ via ACP (`~/.jetbrains/acp.json` with `ocd . acp`). That needs a mode without `-t` that writes only JSON to stdout (all script messages already go to stderr).
