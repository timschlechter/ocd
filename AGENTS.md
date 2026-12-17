# ocd: OpenCode in Docker

This folder contains `ocd`, a bash script that starts OpenCode (terminal version) in a Docker container, confined to a single project folder. It runs on Tim's Mac (Apple Silicon, Docker Desktop, zsh, Ghostty).

## Goals

- The agent must not see or modify anything outside the project folder.
- Search goes only through a private SearXNG, not through external providers (Exa).
- Java development must work: JDK 25, jdtls (LSP), Maven, Testcontainers.
- Committing is allowed, pushing is not: SSH keys stay outside the container.

## Usage

```
ocd                 # current folder as project
ocd ~/path/project  # given folder as project
ocd . debug config  # extra args are passed through to opencode
ocd --stop          # stop the background stack
ocd --rebuild       # rebuild the custom image (latest OpenCode and jdtls)
```

## Files

Everything lives next to the script in this folder (the script resolves its own location, also through a symlink). The folder is on `PATH` via `~/.zshrc`.

In git:

- `compose.yml`: background stack (project `ocd`) on network `ocd-net` with
  - `searxng` (port 127.0.0.1:8888 for own use)
  - `mcp-searxng` (isokoliuk/mcp-searxng, HTTP mode on port 3000; `MCP_HTTP_HOST=0.0.0.0` and `MCP_HTTP_ALLOWED_HOSTS` are required, by default it binds only to 127.0.0.1)
  - `dind` (docker:dind, privileged, tcp 2375 without TLS, volume `dind-data`) for Testcontainers
  Every `ocd` start runs `docker compose up -d`, which applies changes to this file.
- `image/Dockerfile`: eclipse-temurin:25-jdk, git, python3, ripgrep, Maven 3.9.16 (downloaded separately, no second JDK), jdtls (latest snapshot), OpenCode 2 via the official install script at `https://opencode.ai/v2/install` (the plain `/install` only installs OpenCode 1). Image tag `ocd-opencode:latest`.
- `image/mvn`: wrapper script that searches from the current folder up to `/work` for `mvnw` and uses it; otherwise plain Maven.

The image carries label `ocd.hash` (hash of `image/Dockerfile` + `image/mvn`). When it differs from the files, `ocd` rebuilds the image on start. `ocd --rebuild` always builds with `--pull --no-cache`.

Generated on first run, not in git (`.gitignore`):

- `searxng/settings.yml`: JSON API enabled, own secret_key.
- `opencode.json`: container config. Copied once from `~/.config/opencode/opencode.json` with localhost/127.0.0.1 replaced by `host.docker.internal` (for Ollama). After that the script adjusts it with jq:
  - local MCP servers (type local or with `command`) are removed, they don't work in the container
  - `mcp.searxng` becomes remote at `http://mcp-searxng:3000/mcp`
  - `websearch` permission set to deny (v1 `permission`, or v2 `permissions` array)
  - `lsp.jdtls` with command `["jdtls"]` (LSP is off by default in OpenCode)

Earlier versions kept all of this in `~/.config/opencode-docker/` (generated from heredocs, with version markers). If the generated files are missing here, the script copies them over from there once; the old folder can then be deleted.

Container state in `~/.local/share/opencode-docker/` (`data`, `cache`, `m2`), separate from the regular OpenCode data.

## What the container gets

- Mounts: project folder at `/work`; container config read-only; `~/.config/opencode/agents` read-only; `~/.local/share/opencode/auth.json` (provider logins); state folders; its own `.m2` (not the Mac's, because settings.xml may contain passwords).
- XDG variables point to `/oc/config`, `/oc/data`, `/oc/cache`.
- `DOCKER_HOST=tcp://dind:2375`, `TESTCONTAINERS_HOST_OVERRIDE=dind`.
- Git: `safe.directory=/work` via `GIT_CONFIG_*`; name and email from `git -C <project> config`, so `includeIf` works (Jumbo repos under `/Users/tim/jumbo` get the Jumbo address from `~/.gitconfig-jumbo`).
- `--add-host=host.docker.internal:host-gateway` for Ollama on the Mac.
- The script refuses `$HOME` or `/` as project folder, and warns if the git repo lies outside the project folder or is a worktree.

## Deliberate choices

- Don't mount the Mac's Docker socket: the agent could then start a container with your entire home.
- dind is privileged and therefore not watertight: an escape can reach the Docker Desktop VM, which sees the shared folders. Advice: in Docker Desktop, limit File sharing to project folders plus `~/.config` and `~/.local/share`.
- OpenCode Browse (anomalyco/browse) not in the container: it drives the real browser with all its logins, which breaks the isolation. For browser work, just start OpenCode on the Mac.
- The OpenCode desktop app doesn't run in the container; hence the terminal version.

## Status and open items

- Tested: bash syntax, jq adjustments on sample configs, the mvn wrapper script, compose YAML. SearXNG works (MCP status Connected).
- Image build works (OpenCode v2.6.0 on 2026-12-17).
- Not tested: jdtls in the container, Testcontainers via dind.
- Resolved: the browse warning appeared because an earlier script version only set local MCP servers to `enabled: false`; newer OpenCode uses `disabled`. They are now removed. Still to confirm that the warning is gone.
- Possible slow first response: Ollama is loading the model, or jdtls is indexing the project.
- Set the default model with `"model": "provider/model"` in the container config.
- Still to discuss: IntelliJ via ACP (`~/.jetbrains/acp.json` with `ocd . acp`); for that the script must run without `-t` and may only write JSON to stdout.
