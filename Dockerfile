FROM debian:bookworm-slim AS builder
LABEL maintainer=nils@gis-ops.com

WORKDIR /

# Apply security updates in builder to reduce supply-chain risk (fixes libssl, libc6, curl CVEs)
RUN echo "Updating apt-get and installing dependencies..." && \
    apt-get -y update > /dev/null && \
    apt-get -y upgrade --no-install-recommends > /dev/null && \
    apt-get -y install --no-install-recommends > /dev/null \
    ca-certificates \
    git-core \
    build-essential \
    g++ \
    libssl-dev \
    libasio-dev \
    libglpk-dev \
    pkg-config && \
    rm -rf /var/lib/apt/lists/*

ARG VROOM_EXPRESS_RELEASE=v0.12.0

# clone here, since the runner image doesn't have git installed
RUN echo "Cloning and installing vroom-express release/branch ${VROOM_EXPRESS_RELEASE}..." && \
    git clone --branch $VROOM_EXPRESS_RELEASE --single-branch https://github.com/VROOM-Project/vroom-express.git

ARG VROOM_RELEASE=v1.14.0

RUN echo "Cloning and installing vroom release/branch ${VROOM_RELEASE}..." && \
    git clone --branch $VROOM_RELEASE  --single-branch --recurse-submodules https://github.com/VROOM-Project/vroom.git && \
    cd vroom && \
    make -C /vroom/src -j$(nproc)


# node:20-bookworm-slim resolves to the latest Node 20 LTS patch on each build.
# Fixes: CVE-2024-21896 (Critical), CVE-2024-27983, CVE-2025-23166, CVE-2025-55130
# (Critical, requires >=20.20.0), and other Node 20 CVEs.
FROM node:20-bookworm-slim AS runstage

COPY --from=builder /vroom-express/. /vroom-express
COPY --from=builder /vroom/bin/vroom /usr/local/bin

WORKDIR /vroom-express

# Security hardening:
#  1. apt-get upgrade — patches libssl3, curl, libc6, libnghttp2, and other Debian CVEs
#  2. --omit=dev — skips devDependencies (husky, lint-staged, eslint, …), eliminating:
#       • simple-git@1.x  (GHSA-9w5j-4mwv-2wj8, Critical, EPSS 44.5%)
#       • property-expr@1.5.1 (GHSA-6fw4-hr69-g3rv, Critical)
#       • braces, micromatch, cross-spawn, minimatch and other devDep transitive vulns
#  3. npm overrides — forces secure versions of remaining vulnerable transitive prod deps
#  4. npm audit fix — auto-fixes any remaining advisories
#  5. chown + USER node — run as non-root for defence-in-depth
RUN apt-get update > /dev/null && \
    apt-get upgrade -y --no-install-recommends > /dev/null && \
    apt-get install -y --no-install-recommends \
      libssl3 \
      curl \
      libglpk40 \
      > /dev/null && \
    rm -rf /var/lib/apt/lists/* && \
    npm install -g npm@^10 --no-audit --no-fund --ignore-scripts && \
    npm config set loglevel error && \
    npm pkg set \
      'overrides.cross-spawn'='>=7.0.5' \
      'overrides.braces'='>=3.0.3' \
      'overrides.minimatch'='>=9.0.6' \
      'overrides.micromatch'='>=4.0.8' \
      'overrides.glob'='>=10.5.0' \
      'overrides.brace-expansion'='>=2.0.2' \
      'overrides.diff'='>=5.2.2' && \
    npm install --omit=dev --ignore-scripts && \
    { npm audit fix --omit=dev --no-audit --no-fund || true; } && \
    mkdir /conf && \
    chown -R node:node /vroom-express /conf


COPY ./docker-entrypoint.sh /docker-entrypoint.sh

ENV VROOM_DOCKER=osrm \
    VROOM_LOG=/conf

# Run as non-root (node user, uid 1000, shipped in all node:*-slim images)
USER node

HEALTHCHECK --start-period=10s CMD curl --fail -s http://localhost:3000/health || exit 1

EXPOSE 3000
ENTRYPOINT ["/bin/bash"]
CMD ["/docker-entrypoint.sh"]
