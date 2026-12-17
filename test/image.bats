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
  mkdir -p "$TMP/bin" "$TMP/edit"
  printf '#!/bin/sh\necho "edited on host" >> "$2"\n' > "$TMP/bin/code"
  chmod +x "$TMP/bin/code"
  PATH="$TMP/bin:$PATH" ocd_bridge_loop "$TMP/edit" </dev/null 3>&- &
  pid=$!
  echo "original" > "$TMP/note.txt"
  run docker run --rm -v "$TMP:/work" -v "$TMP/edit:/oc/edit" --entrypoint ocd-editor "$IMAGE" /work/note.txt
  rm -rf "$TMP/edit"; wait "$pid"
  [ "$status" -eq 0 ]
  [ "$(cat "$TMP/note.txt")" = "$(printf 'original\nedited on host')" ]
}
