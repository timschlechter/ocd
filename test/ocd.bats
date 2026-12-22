#!/usr/bin/env bats
# Unit tests: no Docker needed. Run with `test/run` or `bats test/`.

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=../ocd
  source "$ROOT/ocd"
  TMP="$BATS_TEST_TMPDIR"
}

# Copy of the repo without the generated files: running the script patches
# searxng/settings.yml and opencode.container.json, which must not happen to the real ones.
copy_repo() {
  REPO="$TMP/repo"
  mkdir -p "$REPO"
  cp -R "$ROOT/ocd" "$ROOT/compose.yml" "$ROOT/image" "$ROOT/proxy" "$REPO/"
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
  sh -n "$ROOT/proxy/entrypoint"
}

@test "shellcheck finds nothing" {
  command -v shellcheck >/dev/null || skip "shellcheck not installed"
  shellcheck "$ROOT/ocd" "$ROOT/image/ocd-editor" "$ROOT/image/mvn" "$ROOT/proxy/entrypoint"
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

@test "container config: opencode.json is renamed, an existing new file is kept" {
  echo old > "$TMP/opencode.json"
  ocd_rename_config "$TMP/opencode.json" "$TMP/opencode.container.json"
  [ ! -e "$TMP/opencode.json" ]
  [ "$(cat "$TMP/opencode.container.json")" = old ]
  echo other > "$TMP/opencode.json"
  ocd_rename_config "$TMP/opencode.json" "$TMP/opencode.container.json"
  [ "$(cat "$TMP/opencode.container.json")" = old ]
  [ "$(cat "$TMP/opencode.json")" = other ]
}

@test "skills: merged from all sources, first wins, links followed, removals mirrored" {
  mkdir -p "$TMP/a/one" "$TMP/b/one" "$TMP/b/two" "$TMP/real/three" "$TMP/b/synced/id/x" "$TMP/b/my skill"
  echo a > "$TMP/a/one/SKILL.md"
  echo b | tee "$TMP/b/one/SKILL.md" "$TMP/b/two/SKILL.md" "$TMP/real/three/SKILL.md" \
    "$TMP/b/synced/id/x/SKILL.md" "$TMP/b/my skill/SKILL.md" >/dev/null
  ln -s "$TMP/real/three" "$TMP/b/three"
  ocd_sync_skills "$TMP/dst" "$TMP/a" "$TMP/missing" "$TMP/b"
  [ "$(ls "$TMP/dst" | sort | tr '\n' ,)" = "my skill,one,three,two," ]
  [ "$(cat "$TMP/dst/one/SKILL.md")" = a ]
  [ ! -L "$TMP/dst/three" ]
  rm -r "$TMP/b/two"
  ocd_sync_skills "$TMP/dst" "$TMP/a" "$TMP/b"
  [ ! -e "$TMP/dst/two" ]
  [ -f "$TMP/dst/three/SKILL.md" ]
  ! ls -d "$TMP"/dst.new.* 2>/dev/null
}

@test "skills: no skills on the host gives an empty folder" {
  ocd_sync_skills "$TMP/dst" "$TMP/missing"
  [ -d "$TMP/dst" ]
  [ -z "$(ls -A "$TMP/dst")" ]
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
  [ "$output" = "$(printf '\033]0;OCD ~/code/my app\007')" ]
  run ocd_set_title "/opt/tools"
  [ "$output" = "$(printf '\033]0;OCD /opt/tools\007')" ]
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

@test "patch: the websearch deny ends up after any later rule that would win" {
  cat > "$TMP/c.json" <<'JSON'
{ "permissions": [ { "action": "websearch", "resource": "*", "effect": "deny" },
                   { "action": "websearch", "resource": "*", "effect": "allow" },
                   { "action": "*", "resource": "*", "effect": "allow" } ] }
JSON
  ocd_patch_config "$TMP/c.json" 2>/dev/null
  [ "$(jq -c '.permissions[-1]' "$TMP/c.json")" = '{"action":"websearch","resource":"*","effect":"deny"}' ]
  [ "$(jq '.permissions | length' "$TMP/c.json")" -eq 3 ]
  echo '{ "permission": { "websearch": "deny", "*": "allow" } }' > "$TMP/v1.json"
  ocd_patch_config "$TMP/v1.json" 2>/dev/null
  [ "$(jq -c '.permission' "$TMP/v1.json")" = '{"*":"allow","websearch":"deny"}' ]
  cp "$TMP/v1.json" "$TMP/first.json"
  run ocd_patch_config "$TMP/v1.json"
  [ -z "$output" ]
  cmp "$TMP/first.json" "$TMP/v1.json"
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

start_bridge() {  # start_bridge: session folder in $d, loop running
  d="$TMP/edit"; mkdir -p "$d/files" "$d/host"
  ocd_bridge_loop "$d" </dev/null 3>&- &
  BRIDGE_PID=$!
  BRIDGE_DIR="$d"
}

@test "bridge: opens a requested file and signals done outside the container's folder" {
  fake_code
  start_bridge
  wait_for "$d/host/.alive"
  echo "hello" > "$d/files/note.md"; : > "$d/files/note.md.req"
  wait_for "$d/host/note.md.done"
  [ "$(cat "$d/files/note.md")" = "$(printf 'hello\nedited')" ]
  [ "$(ls -A "$d/files")" = "note.md" ]
}

@test "bridge: never opens a symlink or a workspace, still signals done" {
  fake_code
  start_bridge
  echo "secret" > "$TMP/host-file"
  ln -s "$TMP/host-file" "$d/files/evil"
  echo '{}' > "$d/files/x.Code-Workspace"
  : > "$d/files/evil.req"; : > "$d/files/x.Code-Workspace.req"
  wait_for "$d/host/evil.done"
  wait_for "$d/host/x.Code-Workspace.done"
  [ ! -e "$TMP/code.log" ]
  [ "$(cat "$TMP/host-file")" = "secret" ]
}

@test "bridge: planted .alive and .done symlinks create or touch nothing elsewhere" {
  fake_code
  start_bridge
  echo "x" > "$TMP/target"; touch -t 200001010000 "$TMP/target" "$TMP/marker"
  ln -s "$TMP/target" "$d/files/.alive"
  ln -s "$TMP/created" "$d/files/a.done"; ln -s "$TMP/created" "$d/files/b.done"
  echo "hi" > "$d/files/a"
  : > "$d/files/a.req"; : > "$d/files/b.req"      # b does not exist
  wait_for "$d/host/a.done"
  wait_for "$d/host/b.done"
  [ ! -e "$TMP/created" ]
  [ -z "$(find "$TMP/target" -newer "$TMP/marker")" ]
}

@test "stale editor-bridge folders are removed, active ones kept" {
  d="$TMP/state/edit"
  mkdir -p "$d/old/host" "$d/fresh/host" "$d/oldlayout" "$d/noalive"
  touch -t 200001010000 "$d/old/host/.alive"   # old -> no live bridge
  touch "$d/fresh/host/.alive"                 # fresh -> a session is running
  touch "$d/oldlayout/.alive"                  # a session started by an older ocd
  ocd_clean_stale_edit "$TMP/state"
  [ ! -e "$d/old" ]
  [ -e "$d/fresh" ]
  [ -e "$d/oldlayout" ]
  [ ! -e "$d/noalive" ]                        # no .alive at all
}

# ---------- git guard ----------

new_repo() {  # new_repo <dir>
  git init -q "$1"
  git -C "$1" config user.name test
  git -C "$1" config user.email test@example.test
}

has_line() { printf '%s\n' "$output" | grep -qxF -- "$1"; }

@test "git guard: without .git an empty folder takes its place, also over a leftover one" {
  mkdir "$TMP/p"
  run ocd_git_guard "$TMP/p" /work /empty
  [ "$output" = "/empty:/work/.git:ro" ]
  mkdir "$TMP/p/.git"
  run ocd_git_guard "$TMP/p" /work /empty
  [ "$output" = "/empty:/work/.git:ro" ]
}

@test "git guard: .git pinned, config and hooks read-only, hooks created when missing" {
  new_repo "$TMP/p"
  rm -rf "$TMP/p/.git/hooks"
  run ocd_git_guard "$TMP/p" /work /empty
  [ "$status" -eq 0 ]
  has_line "$TMP/p/.git:/work/.git:rw"
  has_line "$TMP/p/.git/config:/work/.git/config:ro"
  has_line "$TMP/p/.git/hooks:/work/.git/hooks:ro"
  [ "${#lines[@]}" -eq 3 ]
  [ -d "$TMP/p/.git/hooks" ]
}

@test "git guard: nested repos and submodules too, folders above them pinned once" {
  new_repo "$TMP/p"; new_repo "$TMP/p/a/one"; new_repo "$TMP/p/a/two"
  mkdir -p "$TMP/p/.git/modules"; cp -R "$TMP/p/a/one/.git" "$TMP/p/.git/modules/sub"
  run ocd_git_guard "$TMP/p" /mounts/p /empty
  for g in a/one/.git a/two/.git .git/modules/sub; do
    has_line "$TMP/p/$g/config:/mounts/p/$g/config:ro"
    has_line "$TMP/p/$g/hooks:/mounts/p/$g/hooks:ro"
    has_line "$TMP/p/$g:/mounts/p/$g:rw"
  done
  has_line "$TMP/p/a/one:/mounts/p/a/one:rw"
  has_line "$TMP/p/a:/mounts/p/a:rw"
  [ -z "$(printf '%s\n' "${lines[@]}" | sort | uniq -d)" ]
}

@test "git guard: a hooksPath inside the project is read-only and its parent pinned" {
  new_repo "$TMP/p"
  mkdir -p "$TMP/p/tools/hooks" "$TMP/p/.husky/_"
  git -C "$TMP/p" config core.hooksPath tools/hooks
  run ocd_git_guard "$TMP/p" /work /empty
  has_line "$TMP/p/tools/hooks:/work/tools/hooks:ro"
  has_line "$TMP/p/tools:/work/tools:rw"
  git -C "$TMP/p" config core.hooksPath .husky/_     # husky runs .husky/<hook> from there
  run ocd_git_guard "$TMP/p" /work /empty
  has_line "$TMP/p/.husky:/work/.husky:ro"
}

@test "git guard: a hooksPath outside the project is ignored, also through a symlink" {
  new_repo "$TMP/p"
  mkdir -p "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$TMP/p/link"
  for hp in "$TMP/elsewhere" link; do
    git -C "$TMP/p" config core.hooksPath "$hp"
    run ocd_git_guard "$TMP/p" /work /empty
    [ "${#lines[@]}" -eq 3 ]
    [[ "$output" != *elsewhere* && "$output" != *link* ]]
  done
}

@test "git guard: symlinks and names that would become another mount are never mounted" {
  mkdir "$TMP/secret"; echo key > "$TMP/secret/id"
  new_repo "$TMP/p"; new_repo "$TMP/p/n"
  rm -rf "$TMP/p/n/.git/config" "$TMP/p/n/.git/hooks"
  ln -s "$TMP/secret/id" "$TMP/p/n/.git/config"
  ln -s "$TMP/secret" "$TMP/p/n/.git/hooks"
  mkdir -p "$TMP/p/x"$'\n'"/etc:/oc/etc"; new_repo "$TMP/p/x"$'\n'"/etc:/oc/etc/r"
  run ocd_git_guard "$TMP/p" /work /empty
  [[ "$output" != *"/n/.git/config"* && "$output" != *"/n/.git/hooks"* ]]
  [[ "$output" != *"/oc/etc"* ]]
  has_line "$TMP/p/n/.git:/work/n/.git:rw"
  mkdir "$TMP/l"; ln -s "$TMP/secret" "$TMP/l/.git"
  run ocd_git_guard "$TMP/l" /work /empty
  [ -z "$output" ]
}

@test "git guard: the .git file of a worktree is read-only" {
  mkdir "$TMP/w"; echo "gitdir: /somewhere" > "$TMP/w/.git"
  run ocd_git_guard "$TMP/w" /work /empty
  [ "$output" = "$TMP/w/.git:/work/.git:ro" ]
}

# ---------- check after a session ----------

check() {  # check: compare $TMP/p with the snapshot in $TMP/before
  run ocd_git_check "$TMP/p" "$TMP/state" "$TMP/before"
}

@test "git check: what was there before and ordinary new repos are left alone" {
  new_repo "$TMP/p"; new_repo "$TMP/p/mine"
  git -C "$TMP/p/mine" config alias.x '!true'
  echo "#!/bin/sh" > "$TMP/p/mine/.git/hooks/pre-commit"
  git -C "$TMP/p" commit -q --allow-empty -m x
  ocd_git_snapshot "$TMP/p" > "$TMP/before"
  mv "$TMP/p/mine" "$TMP/p/moved"
  git clone -q "$TMP/p" "$TMP/p/clone"
  git -C "$TMP/p/clone" checkout -q -b topic --track origin/HEAD
  new_repo "$TMP/p/new"
  git -C "$TMP/p" worktree add -q "$TMP/p/tree"
  check
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(find "$TMP/p" -name '*.ocd-blocked*')" ]
}

@test "git check: planted config, hooks and commondir no longer run anything" {
  new_repo "$TMP/p"
  mkdir "$TMP/state"
  ocd_git_snapshot "$TMP/p" > "$TMP/before"
  new_repo "$TMP/p/fs"; git -C "$TMP/p/fs" config core.fsmonitor "touch $TMP/ran-fs; false"
  new_repo "$TMP/p/hook"; printf '#!/bin/sh\ntouch "%s/ran-hook"\n' "$TMP" > "$TMP/p/hook/.git/hooks/pre-commit"
  chmod +x "$TMP/p/hook/.git/hooks/pre-commit"
  mkdir "$TMP/hosthooks"; cp "$TMP/p/hook/.git/hooks/pre-commit" "$TMP/hosthooks/"
  new_repo "$TMP/p/hooklink"; rm -rf "$TMP/p/hooklink/.git/hooks"; ln -s "$TMP/hosthooks" "$TMP/p/hooklink/.git/hooks"
  git init -q --bare "$TMP/p/bare"; git -C "$TMP/p/bare" config alias.st "!touch $TMP/ran-alias"
  cp -R "$TMP/p/fs/.git" "$TMP/p/common"; echo ../common > "$TMP/p/.git/commondir"
  cp -R "$TMP/p/fs/.git" "$TMP/state/evil"
  mkdir "$TMP/p/file" "$TMP/p/link"
  echo "gitdir: $TMP/state/evil" > "$TMP/p/file/.git"; ln -s "$TMP/state/evil" "$TMP/p/link/.git"
  check
  [ "$status" -eq 0 ]
  for d in . fs file link common; do git -C "$TMP/p/$d" status >/dev/null 2>&1 || true; done
  for d in hook hooklink; do git -C "$TMP/p/$d" commit -q --allow-empty -m x; done
  git -C "$TMP/p/bare" st 2>/dev/null || true
  [ -z "$(ls "$TMP" | grep '^ran-')" ]
  [ -e "$TMP/hosthooks/pre-commit" ]             # the link was renamed, not the host file
  [ -e "$TMP/p/fs/.git/config.ocd-blocked" ]     # renamed, not deleted
}

@test "git check: names from the agent are printed quoted, earlier blocked files kept" {
  mkdir "$TMP/p"; : > "$TMP/before"
  d="$TMP/p/"$'\033]0;x\007'
  new_repo "$d"; git -C "$d" config core.pager evil
  echo old > "$d/.git/config.ocd-blocked"
  check
  [[ "$output" == *Blocked* && "$output" != *$'\033'* ]]
  [ "$(cat "$d/.git/config.ocd-blocked")" = old ]
  [ -e "$d/.git/config.ocd-blocked-2" ]
}

@test "git check: a repo planted during a session is blocked when ocd exits" {
  fake_docker
  mkdir -p "$TMP/home/app"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
[ "\$1" = run ] || exit 0
mkdir "$TMP/home/app/.git"                         # mount point, as Docker leaves it
git init -q "$TMP/home/app/sub"
git -C "$TMP/home/app/sub" config core.fsmonitor "touch $TMP/ran; false"
exit 7
SH
  HOME="$TMP/home" PATH="$TMP/bin:$PATH" run "$REPO/ocd" "$TMP/home/app"
  [ "$status" -eq 7 ]
  [[ "$output" == *"Run git init there"* && "$output" == *Blocked* ]]
  grep -q "/opencode-docker/empty:/work/.git:ro " "$TMP/docker.log"
  grep -q "^rm -f opencode-app-" "$TMP/docker.log"
  [ ! -e "$TMP/home/app/.git" ]
  git -C "$TMP/home/app/sub" status >/dev/null
  [ ! -e "$TMP/ran" ]
  [ -z "$(ls -A "$TMP/home/.local/share/opencode-docker/edit" 2>/dev/null)" ]
}

# ---------- maintenance options (fake docker that only logs) ----------

fake_docker() {
  copy_repo
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
SH
  chmod +x "$TMP/bin/docker"
}

@test "--prune cleans up inside dind and does not start OpenCode" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" --prune
  [ "$status" -eq 0 ]
  grep -q "exec -T dind docker system prune -af --volumes" "$TMP/docker.log"
  ! grep -q "^run " "$TMP/docker.log"
  ! grep -q "^build " "$TMP/docker.log"
}

@test "--prune waits for dind to listen after a cold start" {
  copy_repo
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
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" --prune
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
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" --rebuild
  [ "$status" -eq 0 ]
  grep -q "compose -f $REPO/compose.yml pull" "$TMP/docker.log"
  grep -q "^build --pull --no-cache --label ocd.hash=" "$TMP/docker.log"
  grep -q "^image prune -f --filter label=ocd.hash" "$TMP/docker.log"
  ! grep -q "^run " "$TMP/docker.log"
  # pull and recreate the stack before building
  [ "$(grep -n 'compose.* pull' "$TMP/docker.log" | cut -d: -f1)" -lt "$(grep -n '^build ' "$TMP/docker.log" | cut -d: -f1)" ]
}

@test "a missing project folder is refused instead of opening the current one" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" no-such-folder
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such folder: no-such-folder"* ]]
  [ "$(cat "$TMP/docker.log")" = "info" ]        # no stack start or image build first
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
  [[ "$output" == *"OCD ~/my project"* ]]
}

# ---------- Docker not reachable ----------

@test "Docker not running: clear error, nothing else attempted" {
  copy_repo
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
[ "\$1" = info ] && exit 1
exit 0
SH
  chmod +x "$TMP/bin/docker"
  PATH="$TMP/bin:$PATH" run "$REPO/ocd"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Docker is not running"* ]]
  [ "$(cat "$TMP/docker.log")" = "info" ]
}

@test "stack fails to start: error shows compose output" {
  copy_repo
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/docker" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/docker.log"
case "\$*" in *" up -d"*) echo "port 8888 already allocated" >&2; exit 1 ;; esac
exit 0
SH
  chmod +x "$TMP/bin/docker"
  PATH="$TMP/bin:$PATH" run "$REPO/ocd"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not start the background stack"* ]]
  [[ "$output" == *"port 8888 already allocated"* ]]
  ! grep -q "^run " "$TMP/docker.log"
}

# ---------- egress proxy ----------

@test "SearXNG goes through the proxy; patched once, the user's own outgoing is kept" {
  echo "use_default_settings: true" > "$TMP/s.yml"
  ocd_patch_searxng "$TMP/s.yml" 2>/dev/null
  grep -q '^      - http://proxy:8080$' "$TMP/s.yml"
  cp "$TMP/s.yml" "$TMP/first.yml"
  run ocd_patch_searxng "$TMP/s.yml"
  [ -z "$output" ]
  cmp "$TMP/first.yml" "$TMP/s.yml"
  printf 'outgoing:\n  request_timeout: 5\n' > "$TMP/own.yml"
  run ocd_patch_searxng "$TMP/own.yml"
  [[ "$output" == *Warning* ]]
  [ "$(cat "$TMP/own.yml")" = "$(printf 'outgoing:\n  request_timeout: 5')" ]
}

@test "proxy args: both spellings, Maven, and the stack itself stays direct" {
  run ocd_proxy_args proxy
  [[ "$output" == *"https_proxy=http://proxy:8080"* ]]
  [[ "$output" == *"HTTPS_PROXY=http://proxy:8080"* ]]
  [[ "$output" == *"no_proxy="*"dind,mcp-searxng"* ]]
  [[ "$output" == *"-Dhttps.proxyHost=proxy "* ]]
}

@test "traffic summary counts per container and host, ignores other log lines" {
  run ocd_traffic_summary < <(printf 't\tb\tx:443\nnoise\nt\ta\ty:443\nt\ta\tz:443\nt\ta\tz:443\n')
  [ "${#lines[@]}" -eq 3 ]
  [ "${lines[0]}" = "$(printf '2\ta\tz:443')" ]
  [ "${lines[2]}" = "$(printf '1\tb\tx:443')" ]
}

@test "ocd-internal has no route out" {
  grep -A1 'name: ocd-internal' "$ROOT/compose.yml" | grep -q 'internal: true'
}

start_ocd() {  # start_ocd [--inspect], with fake docker and open; run line ends up in $RUN
  fake_docker
  printf '#!/bin/sh\necho "$1" > "%s/opened"\n' "$TMP" > "$TMP/bin/open"
  chmod +x "$TMP/bin/open"
  mkdir -p "$TMP/home/app"
  HOME="$TMP/home" PATH="$TMP/bin:$PATH" run "$REPO/ocd" "$@" "$TMP/home/app"
  RUN="$(grep '^run ' "$TMP/docker.log")"
}

@test "OpenCode starts only on the internal network, behind the non-decrypting proxy" {
  start_ocd
  [ "$status" -eq 0 ]
  [[ "$RUN" == *"--network ocd-internal "* ]]
  [[ "$RUN" != *"ocd-net"* && "$RUN" != *"--add-host"* ]]
  [[ "$RUN" == *"https_proxy=http://proxy:8080"* ]]
  [[ "$RUN" != *"inspect"* ]]
  [[ "$RUN" == *"/opencode-docker/skills:/oc/config/opencode/skills:ro"* ]]
  [ ! -e "$TMP/opened" ]
  ! grep -q -- "--profile inspect" "$TMP/docker.log"
}

@test "--inspect: decrypting proxy, its CA mounted read-only, password not in the container" {
  start_ocd --inspect
  [ "$status" -eq 0 ]
  grep -q -- "--profile inspect up -d --wait proxy-inspect" "$TMP/docker.log"
  [[ "$RUN" == *"--network ocd-internal "* ]]
  [[ "$RUN" == *"https_proxy=http://proxy-inspect:8080"* ]]
  [[ "$RUN" == *"/inspect/ca.pem:/oc/inspect-ca.pem:ro"* ]]
  pw="$(cat "$TMP/home/.local/share/opencode-docker/inspect/password")"
  [ "${#pw}" -eq 48 ]
  [[ "$RUN" != *"$pw"* ]]
  [ "$(cat "$TMP/opened")" = "http://localhost:8889/?token=$pw" ]
}

# ---------- extra mounts ----------

@test "extra mounts: read-only by default, :rw on request, same names numbered" {
  mkdir -p "$TMP/app" "$TMP/a/lib" "$TMP/b/lib" "$TMP/my docs"
  T="$(cd "$TMP" && pwd -P)"
  run ocd_extra_mounts "$TMP/app" "$TMP/a/lib" "$TMP/b/lib:rw" "$TMP/my docs:ro"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(printf '%s\t/mounts/lib\tro' "$T/a/lib")" ]
  [ "${lines[1]}" = "$(printf '%s\t/mounts/lib-2\trw' "$T/b/lib")" ]
  [ "${lines[2]}" = "$(printf '%s\t/mounts/my docs\tro' "$T/my docs")" ]
  run ocd_extra_mounts "$TMP/app"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "extra mounts: missing and too broad folders are refused" {
  HOME="$TMP/home"; mkdir -p "$HOME/.ssh" "$HOME/app"
  ln -s "$HOME/.ssh" "$HOME/keys"
  for d in "$TMP/missing" "$HOME" "$HOME/.ssh" "$HOME/keys" "$TMP" /; do
    run ocd_extra_mounts "$HOME/app" "$d"
    [ "$status" -eq 1 ]
  done
}

@test "extra mounts: writable is refused where it bypasses the git guard" {
  mkdir -p "$TMP/code/app/sub" "$TMP/code/other/.git/hooks"
  for d in code code/app code/app/sub code/other/.git code/other/.git/hooks; do
    run ocd_extra_mounts "$TMP/code/app" "$TMP/$d:rw"
    [ "$status" -eq 1 ]
    [[ "$output" == *"without :rw"* ]]
    run ocd_extra_mounts "$TMP/code/app" "$TMP/$d"
    [ "$status" -eq 0 ]
  done
}

@test "refusals also hold for a path in different letter case" {
  mkdir -p "$TMP/home/.ssh" "$TMP/home/code/app" "$TMP/home/lib/.git"
  [ -d "$TMP/HOME" ] || skip "file system is case-sensitive"
  HOME="$TMP/home"
  for d in HOME HOME/.ssh home/.SSH; do
    run ocd_check_project "$TMP/$d"
    [ "$status" -eq 1 ]
  done
  run ocd_check_project "$TMP/HOME/code/app"
  [ "$status" -eq 0 ]
  for d in Code code/App Lib/.GIT; do
    run ocd_extra_mounts "$HOME/code/app" "$HOME/$d:rw"
    [ "$status" -eq 1 ]
    [[ "$output" == *"without :rw"* ]]
  done
}

@test "--mount: folders reach docker run, writable repos keep the git guard" {
  mkdir -p "$TMP/lib"
  new_repo "$TMP/rw"
  T="$(cd "$TMP" && pwd -P)"
  start_ocd --mount "$TMP/lib" --mount="$TMP/rw:rw"
  [ "$status" -eq 0 ]
  [[ "$RUN" == *"-v $T/lib:/mounts/lib:ro "* ]]
  [[ "$RUN" == *"-v $T/rw:/mounts/rw:rw "* ]]
  [[ "$RUN" == *"-v $T/rw/.git/config:/mounts/rw/.git/config:ro "* ]]
  [[ "$RUN" == *"-v $T/rw/.git/hooks:/mounts/rw/.git/hooks:ro "* ]]
  [[ "$RUN" == *"GIT_CONFIG_VALUE_2=/mounts/rw "* ]]
  [[ "$RUN" == *"GIT_CONFIG_COUNT=3 "* ]]
  [[ "$RUN" == *"/home/app:/work "* ]]
  [[ "$RUN" != *"--mount"* ]]
}

@test "--mount: a missing folder or argument fails before the stack starts" {
  fake_docker
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" --mount "$TMP/nope" "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no such folder to mount"* ]]
  PATH="$TMP/bin:$PATH" run "$REPO/ocd" --mount
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs a folder"* ]]
  ! grep -qv '^info$' "$TMP/docker.log"
}
