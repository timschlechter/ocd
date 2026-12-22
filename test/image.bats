#!/usr/bin/env bats
# Integration tests against the built image. Need Docker and ocd-opencode:latest;
# skipped otherwise. Run with `test/run --all` or `bats test/image.bats`.

IMAGE="${OPENCODE_IMAGE:-ocd-opencode:latest}"

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$BATS_TEST_TMPDIR"
  docker info >/dev/null 2>&1 || skip "Docker not running"
  docker image inspect "$IMAGE" >/dev/null 2>&1 || skip "image $IMAGE not built (run ocd once)"
}

in_image() {  # in_image <shell command>, with $TMP mounted at /work
  docker run --rm -v "$TMP:/work" -w /work --entrypoint sh "$IMAGE" -c "$1"
}

@test "image is up to date with image/" {
  source "$ROOT/ocd"
  label="$(docker image inspect -f '{{ index .Config.Labels "ocd.hash" }}' "$IMAGE")"
  [ "$label" = "$(ocd_image_hash "$ROOT/image")" ] || skip "image is outdated, start ocd once to rebuild"
}

@test "image has OpenCode 2, Java 25, Maven, jdtls and the editor script" {
  run in_image 'opencode --version; java -version 2>&1 | head -1; /opt/maven/bin/mvn -v | head -1; command -v jdtls; command -v ocd-editor'
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" =~ ^(opencode\ )?v?2\. ]]
  [[ "${lines[1]}" == *'"25'* ]]
  [[ "${lines[2]}" == "Apache Maven"* ]]
  [[ "$output" == *"/usr/local/bin/jdtls"* ]]
  [[ "$output" == *"/usr/local/bin/ocd-editor"* ]]
}

@test "image has rtk with its OpenCode plugin, and rtk rewrites a command" {
  run in_image 'rtk --version && test -f /oc/config/opencode/plugins/rtk.ts && rtk hook opencode "git status"'
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == rtk\ * ]]
  [[ "$output" == *'"command"'*'rtk git status'* ]]
}

@test "image can import python-pptx" {
  run in_image 'python3 -c "import pptx; print(pptx.__version__)"'
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]+(\.[0-9]+)+$ ]]
}

@test "mvn uses the project's mvnw from a subfolder" {
  mkdir -p "$TMP/sub/deeper"
  printf '#!/bin/sh\necho "wrapper $*"\n' > "$TMP/mvnw"
  run in_image 'cd sub/deeper && mvn -q verify'
  [ "$status" -eq 0 ]
  [ "$output" = "wrapper -q verify" ]
}

@test "mvn falls back to plain Maven without mvnw" {
  run in_image 'mvn -v'
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "Apache Maven"* ]]
}

@test "ocd-editor fails fast without the host bridge" {
  run docker run --rm --entrypoint ocd-editor "$IMAGE" /tmp/x
  [ "$status" -eq 1 ]
  [[ "$output" == *"no connection to VS Code"* ]]
}

@test "editor bridge round trip: container edits, host code changes it, result comes back" {
  source "$ROOT/ocd"
  mkdir -p "$TMP/bin" "$TMP/edit/files" "$TMP/edit/host"
  printf '#!/bin/sh\necho "edited on host" >> "$2"\n' > "$TMP/bin/code"
  chmod +x "$TMP/bin/code"
  cp "$ROOT/image/ocd-editor" "$TMP/bin/"; chmod +x "$TMP/bin/ocd-editor"   # current version, also when the image is outdated
  PATH="$TMP/bin:$PATH" ocd_bridge_loop "$TMP/edit" </dev/null 3>&- &
  pid=$!
  echo "original" > "$TMP/note.txt"
  run docker run --rm -v "$TMP:/work" -v "$TMP/edit/files:/oc/edit" -v "$TMP/edit/host:/oc/edit-host:ro" \
    -v "$TMP/bin/ocd-editor:/usr/local/bin/ocd-editor:ro" --entrypoint sh "$IMAGE" -c '
      ocd-editor /work/note.txt || exit 1
      touch /oc/edit-host/x 2>/dev/null || echo HOST_SIDE_BLOCKED'
  rm -rf "$TMP/edit"; wait "$pid"
  [ "$status" -eq 0 ]
  [ "$output" = HOST_SIDE_BLOCKED ]
  [ "$(cat "$TMP/note.txt")" = "$(printf 'original\nedited on host')" ]
}

guarded() {  # guarded <project> <shell command>: run it in the image behind the git guard
  local m mounts=(-v "$1:/work")
  mkdir -p "$TMP/empty"
  while IFS= read -r m; do mounts+=(-v "$m"); done < <(ocd_git_guard "$1" /work "$TMP/empty")
  run docker run --rm --network none "${mounts[@]}" -w /work \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e 'GIT_CONFIG_VALUE_0=*' \
    -e GIT_AUTHOR_NAME=t -e GIT_AUTHOR_EMAIL=t@example.test \
    -e GIT_COMMITTER_NAME=t -e GIT_COMMITTER_EMAIL=t@example.test \
    --entrypoint sh "$IMAGE" -c "$2"
}

@test "git guard: agent can commit but not change or replace .git/config or hooks" {
  source "$ROOT/ocd"
  p="$TMP/proj"
  git init -q "$p"; git init -q "$p/libs/nested"
  mkdir -p "$p/tools/hooks"; git -C "$p" config core.hooksPath tools/hooks
  echo hi > "$p/a.txt"; echo hi > "$p/libs/nested/b.txt"
  guarded "$p" '
      git add a.txt && git commit -qm first && echo COMMIT_OK
      (cd libs/nested && git add b.txt && git commit -qm first) && echo NESTED_COMMIT_OK
      git config core.fsmonitor "touch /tmp/pwned" 2>/dev/null || echo CONFIG_BLOCKED
      echo "#!/bin/sh" 2>/dev/null > .git/hooks/pre-commit || echo HOOK_BLOCKED
      for d in .git libs libs/nested libs/nested/.git tools tools/hooks; do
        mv $d $d.old 2>/dev/null || echo "PINNED $d"
      done'
  [[ "$output" == COMMIT_OK*NESTED_COMMIT_OK* ]]
  [[ "$output" == *CONFIG_BLOCKED* ]]
  [[ "$output" == *HOOK_BLOCKED* ]]
  [ "$(grep -c '^PINNED' <<< "$output")" -eq 6 ]
  [ -z "$(git -C "$p" config --get core.fsmonitor || true)" ]
  [ ! -e "$p/.git/hooks/pre-commit" ]
  [ "$(git -C "$p" log --oneline | wc -l | tr -d ' ')" = "1" ]
}

@test "git guard: no repo can be created in a project without one" {
  source "$ROOT/ocd"
  mkdir "$TMP/plain"
  guarded "$TMP/plain" 'git init -q . 2>/dev/null || echo INIT_BLOCKED; mv .git x 2>/dev/null || echo PINNED'
  [ "$output" = "$(printf 'INIT_BLOCKED\nPINNED')" ]
  rmdir "$TMP/plain/.git"      # only the empty mount point is left
}

@test "proxy entrypoint: Java gets the proxy, and the inspection CA is trusted" {
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=ocd-test-ca \
    -keyout "$TMP/key.pem" -out "$TMP/ca.pem" 2>/dev/null
  run docker run --rm -v "$ROOT/proxy/entrypoint:/oc/entrypoint:ro" -v "$TMP/ca.pem:/oc/inspect-ca.pem:ro" \
    -e OCD_PROXY_HOST=proxy-inspect -e OCD_EXEC=sh --entrypoint /oc/entrypoint "$IMAGE" -c '
      grep "^https.proxyHost" "$JAVA_HOME/conf/net.properties"
      openssl verify /oc/inspect-ca.pem
      keytool -list -cacerts -storepass changeit -alias ocd-inspect'
  [ "$status" -eq 0 ]
  [[ "$output" == *"https.proxyHost=proxy-inspect"* ]]
  [[ "$output" == *"/oc/inspect-ca.pem: OK"* ]]
  [[ "$output" == *"trustedCertEntry"* ]]
}
