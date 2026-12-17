# Image for ocd: JDK 25 + Maven + jdtls (Java language server) + OpenCode 2.
# ocd rebuilds it when any file in image/ changes (hash in label ocd.hash).
FROM eclipse-temurin:25-jdk

# bats, jq and shellcheck: so the test suite of ocd itself (test/run) also runs in here
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      curl ca-certificates git python3 python3-pip ripgrep unzip \
      bats jq shellcheck \
 && rm -rf /var/lib/apt/lists/*

# python-pptx for building .pptx files. No python3-pptx package on Ubuntu 26.04, so pip;
# --break-system-packages is needed (PEP 668) and harmless in a throwaway image.
RUN python3 -m pip install --no-cache-dir --root-user-action=ignore --break-system-packages python-pptx

# Maven (downloaded separately, so no second JDK comes along)
ARG MAVEN_VERSION=3.9.16
RUN mkdir -p /opt/maven \
 && curl -fsSL https://archive.apache.org/dist/maven/maven-3/${MAVEN_VERSION}/binaries/apache-maven-${MAVEN_VERSION}-bin.tar.gz \
    | tar -xz -C /opt/maven --strip-components=1

# 'mvn' uses the project's mvnw when there is one, plain Maven otherwise
COPY mvn /usr/local/bin/mvn
RUN chmod +x /usr/local/bin/mvn

# jdtls: Eclipse JDT Language Server (latest snapshot)
RUN mkdir -p /opt/jdtls \
 && curl -fsSL https://download.eclipse.org/jdtls/snapshots/jdt-language-server-latest.tar.gz \
    | tar -xz -C /opt/jdtls \
 && ln -s /opt/jdtls/bin/jdtls /usr/local/bin/jdtls

# OpenCode 2 (https://opencode.ai/install only installs OpenCode 1)
RUN curl -fsSL https://opencode.ai/v2/install | bash \
 && ln -s /root/.opencode/bin/opencode /usr/local/bin/opencode

# Docker CLI (+ buildx), talking to dind through DOCKER_HOST, so `test/run --all` works in here.
# Adds no access: the container could already reach dind's API on ocd-net.
COPY --from=docker:cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker:cli /usr/local/libexec/docker/cli-plugins/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx

# $EDITOR: opens files in VS Code on the host through the bridge in ocd
COPY ocd-editor /usr/local/bin/ocd-editor
RUN chmod +x /usr/local/bin/ocd-editor

WORKDIR /work
ENTRYPOINT ["opencode"]
