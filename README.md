# ocd: OpenCode in Docker

Run [OpenCode](https://opencode.ai) (terminal version) in a Docker container that can only see one project folder. Web search goes through your own SearXNG instead of an external provider, Java development works out of the box, and Testcontainers runs against a private Docker-in-Docker daemon.

## Why

- **Confinement**: the agent sees and modifies only the project folder, mounted at `/work`. Your home folder, SSH keys and the host Docker socket stay outside.
- **Private search**: a local SearXNG is wired in as an MCP server; OpenCode's built-in websearch (Exa) is denied.
- **Visible traffic**: the container has no direct internet access; everything goes out through a local proxy that logs which hosts are contacted (`ocd --traffic`). `ocd --inspect` also shows what is in the requests.
- **Java ready**: JDK 25, Maven (uses the project's `mvnw` when present), and jdtls as language server.
- **Testcontainers**: containers the agent starts run inside a separate `docker:dind` daemon, not on your host.
- **Commit, no push**: git name and email come from your host config; pushing is left to you. `.git/config` and the git hooks are read-only in the container, so the agent cannot plant code that git on your host would run.
- **VS Code as editor**: when `code` is on your host `PATH`, OpenCode's external editor (`/editor`) opens in VS Code on the host; close the tab to send the text back.

## Requirements

- Docker Desktop (or another Docker engine with `docker compose`)
- bash, `jq`, `openssl`
- An existing OpenCode setup on the host (optional): `~/.config/opencode/opencode.json` and provider logins in `~/.local/share/opencode/auth.json` are reused - copied once into the container state, so the container never writes your host files.

Developed on macOS (Apple Silicon).

## Install

```bash
git clone <this repo> ~/code/ocd
echo 'export PATH="$HOME/code/ocd:$PATH"' >> ~/.zshrc
```

Or symlink `ocd` into a folder on your `PATH`; the script finds its own files through the symlink.

## Usage

```
ocd                 # current folder as project
ocd ~/path/project  # given folder as project
ocd . debug config  # extra args are passed through to opencode
ocd --inspect       # same as ocd, but read along with the traffic in a web UI
ocd --traffic       # list the hosts contacted so far, per container
ocd --stop          # stop the background stack
ocd --rebuild       # update everything: new OpenCode and jdtls, new stack images
ocd --prune         # free disk space used by Testcontainers inside dind
```

The first run builds the image (a few minutes) and starts the background stack. Nothing updates by itself: run `ocd --rebuild` now and then (e.g. monthly) and `ocd --prune` when dind takes too much disk space (it keeps every image your tests pulled). SearXNG is also available for your own use at http://localhost:8888.

## How it works

| File | Purpose |
| --- | --- |
| `ocd` | The launcher script. |
| `proxy/` | Proxy addon (traffic log) and the entrypoint that points Java at the proxy. |
| `compose.yml` | Background stack on networks `ocd-net` and `ocd-internal` (no internet): `proxy` (mitmproxy), `proxy-inspect` (only with `--inspect`), `searxng`, `mcp-searxng` (MCP over HTTP), `dind`. |
| `image/Dockerfile` | Image `ocd-opencode:latest`: JDK 25, Maven, jdtls, OpenCode 2, python-pptx, RTK (OpenCode plugin that compacts shell-command output to save tokens; disable per session with `RTK_DISABLED=1`). Rebuilt automatically when any file in `image/` changes. |
| `image/mvn` | Maven wrapper that prefers the project's `mvnw`. |
| `image/ocd-editor` | `$EDITOR` inside the container; hands the file to VS Code on the host. |
| `opencode.json` | Container config, generated on first run from your host config (not in git). |
| `searxng/settings.yml` | SearXNG config with a random secret key, generated on first run (not in git). |

The generated `opencode.json` is a copy of your host config with `localhost` replaced by `host.docker.internal` (so Ollama on the host keeps working), local MCP servers removed, SearXNG added, websearch denied, jdtls enabled, session sharing (public links on opencode.ai) turned off unless you set `share` yourself, and the [Dynamic Context Pruning](https://github.com/Tarquinen/opencode-dynamic-context-pruning) plugin added at a pinned version (drops stale tool output from the context; installed once on first start). Keep a DCP entry with another version to pin your own. Edit it freely afterwards, for example to set `"model": "provider/model"`.

The VS Code bridge works through a per-session folder shared with the container (`~/.local/share/opencode-docker/edit/<pid>`): `ocd-editor` drops a copy of the file plus a request marker there, `ocd` on the host runs `code --wait` on that copy and signals back when the tab is closed. The host side only opens regular files inside that folder, never symlinks.

Container state (sessions, caches, Maven repository) lives in `~/.local/share/opencode-docker/`, separate from your regular OpenCode data.

## Skills

The image contains the engineering and productivity [skills by Matt Pocock](https://github.com/mattpocock/skills) (MIT), pinned to one commit. Load one by mentioning it, e.g. `@grill-me`. Run `@setup-matt-pocock-skills` once per project, and pick local files as issue tracker: the container has no GitHub login. To update, change `MATTPOCOCK_SKILLS_COMMIT` in `image/Dockerfile`; the next start rebuilds the image. `ocd --rebuild` keeps the pinned version. Skills from your host config are not used.

## Network traffic

The OpenCode container is only on `ocd-internal`, a Docker network without a route out. The `proxy` service (mitmproxy) is its way to the internet and to Ollama on the host; a tool that ignores the proxy settings gets no connection. SearXNG sends its searches through the same proxy.

- **Normally** the proxy passes TLS through untouched and logs only time, container and host. `ocd --traffic` summarizes that log. The log is cleared when the proxy container is recreated, e.g. by `ocd --stop`.
- **`ocd --inspect [folder]`** sends that session through a second proxy that decrypts TLS, and opens its web UI (http://localhost:8889, with a password). Requests are shown in full, including prompts and tokens; streamed model output is not kept. Everything stays in the memory of that container until `ocd --stop`. Other sessions and SearXNG are not decrypted. Tools that pin their certificates can fail in this mode.

`dind` is not covered: it has direct internet access for pulling images, and so do the containers the agent starts in it. The log shows what normally leaves; it does not stop an agent that deliberately goes through `dind`. Nothing is blocked either: every host is allowed.

## Security notes

- The host Docker socket is never mounted; otherwise the agent could start a container with your whole home folder.
- Your `auth.json` (provider logins) is copied once into the container state and never mounted: the container cannot write or destroy it.
- Git on the host runs code from `.git/config` (`core.fsmonitor`, `core.hooksPath`, aliases, filters) and from hooks. Those are mounted read-only: `.git/config`, `.git/hooks` and a `core.hooksPath` inside the project (e.g. husky). Commits work; git commands that write config (`git remote add`, `git config`) fail in the container, run them on the host.
- Other files your host tools execute are still writable: `mvnw` and `.mvn/`, `.envrc`, `.vscode/tasks.json`, `.idea/` run configurations, `package.json` scripts. Review agent changes to those before running them on the host.
- `dind` runs privileged, so it is not a hard boundary: an escape reaches the Docker Desktop VM, which sees the shared folders. Limit what the VM sees in Docker Desktop under **Settings → Resources → File sharing**: remove `/Users` and add only
  - the folder with your projects (and this repo, which holds `opencode.json` and `searxng/`), e.g. `~/code`
  - `~/.config/opencode` (for `agents/`)
  - `~/.local/share` (for `opencode/auth.json` and `opencode-docker/`)

  Keep `/private`, `/tmp` and `/var/folders` (temp files; the integration tests mount from there). A project outside the shared folders fails with "mounts denied" until you add it.
- Browser automation is deliberately not included, since it would drive your real browser with all its logins.

## Tests

```bash
brew install bats-core jq shellcheck
test/run          # unit tests, no Docker needed
test/run --all    # plus integration tests against the built image
```

The image ships `bats`, `jq`, `shellcheck` and the Docker CLI, so `test/run --all` also works inside an `ocd` session on this repo. There Docker is the private `dind`: the first `--all` builds the image inside dind (a few minutes; kept until `ocd --prune`), and temp files go to `/ocd-shared`, a volume dind sees at the same path, so the tests' bind mounts work.

## License

[MIT](LICENSE)
