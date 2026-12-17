# Image voor ocd: JDK 25 + Maven + jdtls (Java language server) + OpenCode 2.
# ocd bouwt opnieuw als een bestand in image/ verandert (hash in label ocd.hash).
FROM eclipse-temurin:25-jdk

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      curl ca-certificates git python3 ripgrep unzip \
 && rm -rf /var/lib/apt/lists/*

# Maven (los gedownload, zodat er geen tweede JDK meekomt)
ARG MAVEN_VERSION=3.9.16
RUN mkdir -p /opt/maven \
 && curl -fsSL https://archive.apache.org/dist/maven/maven-3/${MAVEN_VERSION}/binaries/apache-maven-${MAVEN_VERSION}-bin.tar.gz \
    | tar -xz -C /opt/maven --strip-components=1

# 'mvn' gebruikt ./mvnw als het project die heeft, anders gewone Maven
COPY mvn /usr/local/bin/mvn
RUN chmod +x /usr/local/bin/mvn

# jdtls: Eclipse JDT Language Server (nieuwste snapshot)
RUN mkdir -p /opt/jdtls \
 && curl -fsSL https://download.eclipse.org/jdtls/snapshots/jdt-language-server-latest.tar.gz \
    | tar -xz -C /opt/jdtls \
 && ln -s /opt/jdtls/bin/jdtls /usr/local/bin/jdtls

# OpenCode 2 (https://opencode.ai/install installeert alleen OpenCode 1)
RUN curl -fsSL https://opencode.ai/v2/install | bash \
 && ln -s /root/.opencode/bin/opencode /usr/local/bin/opencode

# $EDITOR: opent bestanden in VS Code op de Mac via de brug in ocd
COPY ocd-editor /usr/local/bin/ocd-editor
RUN chmod +x /usr/local/bin/ocd-editor

WORKDIR /work
ENTRYPOINT ["opencode"]
