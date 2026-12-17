#!/usr/bin/env bats
# Unit tests: no Docker needed. Run with `test/run` or `bats test/`.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=../ocd
  source "$ROOT/ocd"
  TMP="$BATS_TEST_TMPDIR"
}

BRIDGE_DIR=""
BRIDGE_PID=""

teardown() {
  # A bridge test that fails midway must not leave its loop running.
  if [[ -n "$BRIDGE_DIR" ]]; then rm -rf "$BRIDGE_DIR"; fi
  if [[ -n "$BRIDGE_PID" ]]; then wait "$BRIDGE_PID" 2>/dev/null || true; fi
}

# ---------- static checks ----------

@test "scripts have valid syntax" {
  bash -n "$ROOT/ocd"
  sh -n "$ROOT/image/ocd-editor"
  sh -n "$ROOT/image/mvn"
}

@test "shellcheck finds nothing" {
  command -v shellcheck >/dev/null || skip "shellcheck not installed"
  shellcheck "$ROOT/ocd" "$ROOT/image/ocd-editor" "$ROOT/image/mvn"
}

@test "Dockerfile installs OpenCode 2, not the v1-only installer" {
  grep -q 'curl .*https://opencode.ai/v2/install' "$ROOT/image/Dockerfile"
  run grep -q 'curl .*https://opencode.ai/install' "$ROOT/image/Dockerfile"
  [ "$status" -ne 0 ]
}

@test "sourcing ocd only defines functions, runs nothing" {
  run bash -c "source '$ROOT/ocd'; declare -F main ocd_patch_config ocd_bridge_loop"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
}

# ---------- helpers ----------

@test "ocd_dir resolves through a symlink" {
  ln -s "$ROOT/ocd" "$TMP/ocd-link"
  run bash -c "source '$TMP/ocd-link'; ocd_dir"
  [ "$output" = "$ROOT" ]
}

@test "project check refuses HOME and /" {
  run ocd_check_project "$HOME"
  [ "$status" -eq 1 ]
  run ocd_check_project /
  [ "$status" -eq 1 ]
  run ocd_check_project "$TMP"
  [ "$status" -eq 0 ]
}

@test "project check refuses home, its ancestors, its dot folders and symlinks to them" {
  HOME="$TMP/home"; mkdir -p "$HOME/.ssh" "$HOME/project"
  ln -s "$HOME/.ssh" "$TMP/sshlink"
  run ocd_check_project "$HOME"                # the home folder itself
  [ "$status" -eq 1 ]
  run ocd_check_project "$HOME/.ssh"           # a dot folder
  [ "$status" -eq 1 ]
  run ocd_check_project "$TMP/sshlink"         # a symlink to a dot folder
  [ "$status" -eq 1 ]
  run ocd_check_project "$(dirname "$HOME")"   # an ancestor of home
  [ "$status" -eq 1 ]
  run ocd_check_project "$HOME/project"        # a normal project stays allowed
  [ "$status" -eq 0 ]
}

@test "image hash changes when any file in image/ changes" {
  cp -R "$ROOT/image" "$TMP/image"
  before="$(ocd_image_hash "$TMP/image")"
  [ "$before" = "$(ocd_image_hash "$ROOT/image")" ]
  echo "# change" >> "$TMP/image/ocd-editor"
  [ "$(ocd_image_hash "$TMP/image")" != "$before" ]
}

@test "image hash counts dotfiles and files in subfolders" {
  cp -R "$ROOT/image" "$TMP/image"
  before="$(ocd_image_hash "$TMP/image")"
  echo "x" > "$TMP/image/.dockerignore"
  [ "$(ocd_image_hash "$TMP/image")" != "$before" ]        # a dotfile is counted
  rm "$TMP/image/.dockerignore"
  mkdir -p "$TMP/image/sub"
  echo "y" > "$TMP/image/sub/extra"
  [ "$(ocd_image_hash "$TMP/image")" != "$before" ]        # a file in a subfolder is counted
}

@test "host config copy points localhost at host.docker.internal" {
  cat > "$TMP/in.json" <<'JSON'
{ "provider": { "ollama": { "options": { "baseURL": "http://localhost:11434/v1" } },
                "other":  { "options": { "baseURL": "https://127.0.0.1:8080" } } } }
JSON
  ocd_copy_host_config "$TMP/in.json" "$TMP/out.json"
  [ "$(jq -r '.provider.ollama.options.baseURL' "$TMP/out.json")" = "http://host.docker.internal:11434/v1" ]
  [ "$(jq -r '.provider.other.options.baseURL' "$TMP/out.json")" = "https://host.docker.internal:8080" ]
}

@test "host auth: copied once into container state, host file left alone" {
  echo '{"openai":{"key":"host-secret"}}' > "$TMP/auth.json"
  ocd_copy_host_auth "$TMP/auth.json" "$TMP/state/opencode/auth.json"
  [ "$(cat "$TMP/state/opencode/auth.json")" = '{"openai":{"key":"host-secret"}}' ]
  echo '{"openai":{"key":"rotated"}}' > "$TMP/state/opencode/auth.json"
  ocd_copy_host_auth "$TMP/auth.json" "$TMP/state/opencode/auth.json"
  [ "$(cat "$TMP/state/opencode/auth.json")" = '{"openai":{"key":"rotated"}}' ]
  ocd_copy_host_auth "$TMP/missing.json" "$TMP/state2/opencode/auth.json"
  [ ! -e "$TMP/state2/opencode/auth.json" ]
}

@test "terminal title is set to the project folder, ~ under home" {
  HOME=/Users/tim run ocd_set_title "/Users/tim/code/my app"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '\033]0;ocd: ~/code/my app\007')" ]
  run ocd_set_title "/opt/tools"
  [ "$output" = "$(printf '\033]0;ocd: /opt/tools\007')" ]
}

# ---------- config patching ----------

@test "patch: v1 config gets SearXNG, websearch denied, local MCP removed, jdtls on" {
  cat > "$TMP/c.json" <<'JSON'
{ "model": "ollama/qwen",
  "permission": "ask",
  "mcp": { "browse": { "type": "local", "command": ["npx", "browse"] },
           "legacy": { "command": ["foo"] },
           "remote-one": { "type": "remote", "url": "https://example.test/mcp" } } }
JSON
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  c="$TMP/c.json"
  [ "$(jq -r '.model' "$c")" = "ollama/qwen" ]
  [ "$(jq -r '.mcp.searxng.url' "$c")" = "http://mcp-searxng:3000/mcp" ]
  [ "$(jq -r '.mcp | has("browse") or has("legacy")' "$c")" = "false" ]
  [ "$(jq -r '.mcp["remote-one"].type' "$c")" = "remote" ]
  [ "$(jq -r '.permission["*"]' "$c")" = "ask" ]
  [ "$(jq -r '.permission.websearch' "$c")" = "deny" ]
  [ "$(jq -c '.lsp.jdtls.command' "$c")" = '["jdtls"]' ]
}

@test "patch: v2 config gets a websearch deny rule in permissions" {
  echo '{ "permissions": [ { "action": "bash", "resource": "*", "effect": "ask" } ] }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq '[.permissions[] | select(.action == "websearch" and .effect == "deny")] | length' "$TMP/c.json")" -eq 1 ]
  [ "$(jq -r 'has("permission")' "$TMP/c.json")" = "false" ]
}

@test "patch: running twice changes nothing" {
  echo '{ "permissions": [], "mcp": { "x": { "type": "local", "command": ["x"] } } }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  cp "$TMP/c.json" "$TMP/first.json"
  run ocd_patch_config "$TMP/c.json"
  [ -z "$output" ]
  cmp "$TMP/first.json" "$TMP/c.json"
}

@test "patch: autoupdate is turned off when not set" {
  echo '{}' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -r '.autoupdate' "$TMP/c.json")" = "false" ]
}

@test "patch: an existing autoupdate value is kept" {
  echo '{ "autoupdate": "notify" }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -r '.autoupdate' "$TMP/c.json")" = "notify" ]
}

@test "patch: session sharing is turned off when not set" {
  echo '{}' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -r '.share' "$TMP/c.json")" = "disabled" ]
}

@test "patch: an explicit share setting is kept" {
  echo '{ "share": "manual" }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -r '.share' "$TMP/c.json")" = "manual" ]
}

@test "patch: DCP plugin added pinned to v2 plugins, next to existing ones" {
  echo '{ "plugins": ["other"] }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -c '.plugins' "$TMP/c.json")" = "[\"other\",\"$OCD_DCP_PLUGIN\"]" ]
  [[ "$OCD_DCP_PLUGIN" == *@[0-9]* ]]   # pinned, never @latest
}

@test "patch: DCP goes into a v1 plugin list, and an existing DCP version is kept" {
  echo '{ "plugin": ["x"] }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -c '.plugin' "$TMP/c.json")" = "[\"x\",\"$OCD_DCP_PLUGIN\"]" ]
  [ "$(jq 'has("plugins")' "$TMP/c.json")" = "false" ]
  echo '{ "plugins": ["@tarquinen/opencode-dcp@1.0.0"] }' > "$TMP/c.json"
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -c '.plugins' "$TMP/c.json")" = '["@tarquinen/opencode-dcp@1.0.0"]' ]
}

@test "patch: unparseable config is left alone with a warning" {
  printf '{ // comment\n "a": 1 }\n' > "$TMP/c.json"
  cp "$TMP/c.json" "$TMP/orig.json"
  run ocd_patch_config "$TMP/c.json"
  [[ "$output" == *"could not update"* ]]
  cmp "$TMP/orig.json" "$TMP/c.json"
}

@test "patch: SearXNG already present still gets the websearch deny" {
  cat > "$TMP/c.json" <<'JSON'
{ "permissions": [],
  "mcp": { "searxng": { "type": "remote", "url": "http://mcp-searxng:3000/mcp", "enabled": true } } }
JSON
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq '[.permissions[] | select(.action == "websearch" and .effect == "deny")] | length' "$TMP/c.json")" -eq 1 ]
}

@test "patch: no second websearch deny when a local MCP server is added later" {
  cat > "$TMP/c.json" <<'JSON'
{ "permissions": [ { "action": "websearch", "resource": "*", "effect": "deny" } ],
  "mcp": { "searxng": { "type": "remote", "url": "http://mcp-searxng:3000/mcp", "enabled": true },
           "browse": { "type": "local", "command": ["npx", "browse"] } } }
JSON
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq '[.permissions[] | select(.action == "websearch" and .effect == "deny")] | length' "$TMP/c.json")" -eq 1 ]
  [ "$(jq '.mcp | has("browse")' "$TMP/c.json")" = "false" ]
}

@test "patch: an explicit websearch allow becomes deny when SearXNG is present" {
  cat > "$TMP/c.json" <<'JSON'
{ "permission": { "websearch": "allow", "*": "ask" },
  "mcp": { "searxng": { "type": "remote", "url": "http://mcp-searxng:3000/mcp", "enabled": true } } }
JSON
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -r '.permission.websearch' "$TMP/c.json")" = "deny" ]
  [ "$(jq -r '.permission["*"]' "$TMP/c.json")" = "ask" ]
}

# ---------- editor bridge, host side ----------

# Fake `code`: logs the file it was asked to open and appends a line to it.
fake_code() {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/code" <<SH
#!/bin/sh
echo "\$2" >> "$TMP/code.log"
echo "edited" >> "\$2"
SH
  chmod +x "$TMP/bin/code"
  PATH="$TMP/bin:$PATH"
}

wait_for() {  # wait_for <file>, up to 5 s
  local i
  for i in $(seq 50); do [ -e "$1" ] && return 0; sleep 0.1; done
  return 1
}

@test "bridge: opens a requested file and signals done" {
  fake_code
  d="$TMP/edit"; mkdir -p "$d"
  ocd_bridge_loop "$d" </dev/null 3>&- &
  BRIDGE_PID=$!
  BRIDGE_DIR="$d"
  wait_for "$d/.alive"
  echo "hello" > "$d/note.md"; : > "$d/note.md.req"
  wait_for "$d/note.md.done"
  [ "$(cat "$d/note.md")" = "$(printf 'hello\nedited')" ]
  [ ! -e "$d/note.md.req" ]
}

@test "bridge: never opens a symlink, still signals done" {
  fake_code
  d="$TMP/edit"; mkdir -p "$d"
  echo "secret" > "$TMP/host-file"
  ln -s "$TMP/host-file" "$d/evil"
  ocd_bridge_loop "$d" </dev/null 3>&- &
  BRIDGE_PID=$!
  BRIDGE_DIR="$d"
  : > "$d/evil.req"
  wait_for "$d/evil.done"
  [ ! -e "$TMP/code.log" ]
  [ "$(cat "$TMP/host-file")" = "secret" ]
}

@test "bridge: replaces a symlinked .alive instead of touching its target" {
  d="$TMP/edit"; mkdir -p "$d"
  echo "x" > "$TMP/target"; touch -t 200001010000 "$TMP/target"
  touch -t 200001010000 "$TMP/marker"   # anything newer than this was touched
  ln -s "$TMP/target" "$d/.alive"
  ocd_bridge_loop "$d" </dev/null 3>&- &
  BRIDGE_PID=$!
  BRIDGE_DIR="$d"
  sleep 1
  [ ! -L "$d/.alive" ]
  [ -z "$(find "$TMP/target" -newer "$TMP/marker")" ]
}

@test "stale editor-bridge folders are removed, active ones kept" {
  d="$TMP/state/edit"
  mkdir -p "$d/old" "$d/fresh" "$d/noalive"
  touch -t 200001010000 "$d/old/.alive"   # old -> no live bridge
  touch "$d/fresh/.alive"                 # fresh -> a session is running
  ocd_clean_stale_edit "$TMP/state"
  [ ! -e "$d/old" ]
  [ -e "$d/fresh" ]
  [ ! -e "$d/noalive" ]                   # no .alive at all
}

# ---------- .git guard ----------

new_repo() {  # new_repo <dir>
  git init -q "$1"
  git -C "$1" config user.name test
  git -C "$1" config user.email test@example.test
}

@test "git guard: nothing for a folder without .git" {
  run ocd_git_guard "$TMP"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "git guard: config and hooks, hooks created when missing" {
  new_repo "$TMP/p"
  rm -rf "$TMP/p/.git/hooks"
  run ocd_git_guard "$TMP/p"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$TMP/p/.git/config" ]
  [ "${lines[1]}" = "$TMP/p/.git/hooks" ]
  [ "${#lines[@]}" -eq 2 ]
  [ -d "$TMP/p/.git/hooks" ]
}

@test "git guard: a hooksPath inside the project is protected too" {
  new_repo "$TMP/p"
  mkdir -p "$TMP/p/.husky/_"
  git -C "$TMP/p" config core.hooksPath .husky/_
  run ocd_git_guard "$TMP/p"
  [ "${lines[2]}" = "$TMP/p/.husky/_" ]
}

@test "git guard: a hooksPath outside the project is ignored" {
  new_repo "$TMP/p"
  mkdir -p "$TMP/elsewhere"
  git -C "$TMP/p" config core.hooksPath "$TMP/elsewhere"
  run ocd_git_guard "$TMP/p"
  [ "${#lines[@]}" -eq 2 ]
}

@test "git guard: a worktree (.git file) is skipped" {
  new_repo "$TMP/p"
  echo "gitdir: /somewhere" > "$TMP/w.git"
  mkdir "$TMP/w"; mv "$TMP/w.git" "$TMP/w/.git"
  run ocd_git_guard "$TMP/w"
  [ -z "$output" ]
}

# ---------- maintenance options (fake docker that only logs) ----------

fake_docker() {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
SH
  chmod +x "$TMP/bin/docker"
}

@test "--prune cleans up inside dind and does not start OpenCode" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd" --prune
  [ "$status" -eq 0 ]
  grep -q "exec -T dind docker system prune -af --volumes" "$TMP/docker.log"
  ! grep -q "^run " "$TMP/docker.log"
  ! grep -q "^build " "$TMP/docker.log"
}

@test "--prune waits for dind to listen after a cold start" {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
case "\$*" in
  *"exec -T dind docker info"*)
    n=\$(cat "$TMP/n" 2>/dev/null || echo 0)
    echo \$((n + 1)) > "$TMP/n"
    [ "\$n" -ge 1 ] && exit 0
    exit 1
    ;;
esac
exit 0
SH
  chmod +x "$TMP/bin/docker"
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd" --prune
  [ "$status" -eq 0 ]
  grep -q "exec -T dind docker system prune -af --volumes" "$TMP/docker.log"
}

@test "--stop stops the stack and creates no config files" {
  fake_docker
  cp "$ROOT/ocd" "$TMP/ocd"; chmod +x "$TMP/ocd"
  PATH="$TMP/bin:$PATH" run "$TMP/ocd" --stop
  [ "$status" -eq 0 ]
  grep -q "compose -f $TMP/compose.yml down" "$TMP/docker.log"
  [ ! -e "$TMP/searxng" ]                        # no config files created
  ! grep -qE "^(build|run|up) " "$TMP/docker.log"
}

@test "--rebuild pulls stack images, rebuilds, removes only old ocd images" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd" --rebuild
  [ "$status" -eq 0 ]
  grep -q "compose -f $ROOT/compose.yml pull" "$TMP/docker.log"
  grep -q "^build --pull --no-cache --label ocd.hash=" "$TMP/docker.log"
  grep -q "^image prune -f --filter label=ocd.hash" "$TMP/docker.log"
  ! grep -q "^run " "$TMP/docker.log"
  # pull and recreate the stack before building
  [ "$(grep -n 'compose.* pull' "$TMP/docker.log" | cut -d: -f1)" -lt "$(grep -n '^build ' "$TMP/docker.log" | cut -d: -f1)" ]
}

@test "a missing project folder is refused instead of opening the current one" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd" no-such-folder
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such folder: no-such-folder"* ]]
  ! grep -q "^run " "$TMP/docker.log"
}

@test "a project folder with spaces gets a usable container name" {
  fake_docker
  cp "$ROOT/ocd" "$TMP/ocd"; chmod +x "$TMP/ocd"
  cp -R "$ROOT/image" "$TMP/image"
  mkdir -p "$TMP/searxng" "$TMP/home/my project"
  echo "use_default_settings: true" > "$TMP/searxng/settings.yml"
  HOME="$TMP/home" PATH="$TMP/bin:$PATH" run "$TMP/ocd" "$TMP/home/my project"
  [ "$status" -eq 0 ]
  grep -Eq "name opencode-my-project-[0-9]+" "$TMP/docker.log"
  [[ "$output" == *"ocd: ~/my project"* ]]
}

# ---------- Docker not reachable ----------

@test "Docker not running: clear error, nothing else attempted" {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
[ "\$1" = info ] && exit 1
exit 0
SH
  chmod +x "$TMP/bin/docker"
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Docker is not running"* ]]
  [ "$(cat "$TMP/docker.log")" = "info" ]
}

@test "stack fails to start: error shows compose output" {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
case "\$*" in *" up -d"*) echo "port 8888 already allocated" >&2; exit 1 ;; esac
exit 0
SH
  chmod +x "$TMP/bin/docker"
  PATH="$TMP/bin:$PATH" run "$ROOT/ocd"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not start the background stack"* ]]
  [[ "$output" == *"port 8888 already allocated"* ]]
  ! grep -q "^run " "$TMP/docker.log"
}
