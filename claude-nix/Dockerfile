# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# Docker Sandboxes (sbx) template: Claude Code + single-user Nix with
# flakes, direnv and nix-direnv. A project's `.envrc` (`use flake`) is
# loaded automatically before every shell command Claude runs.
#
# Build and load with ./build.sh, then:
#   sbx run --pull never --template localhost/claude-nix:latest claude ~/src/project

# Pinned by digest for reproducible builds; Renovate bumps the digest.
# renovate: datasource=docker
ARG BASE_IMAGE=docker.io/docker/sandbox-templates:claude-code@sha256:30ec2b1bb76e3993aff912c553a5c249ad95b595249a32fde7158eafb71bda25
FROM ${BASE_IMAGE}

# --- system layer (root) ----------------------------------------------
USER root

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git xz-utils \
 && rm -rf /var/lib/apt/lists/* \
 # Single-user Nix: the store is owned by the agent user, no daemon.
 && install -d -m 0755 -o agent -g agent /nix \
 && install -d -m 0755 /etc/nix /usr/local/share/claude-nix

COPY nix.conf /etc/nix/nix.conf
COPY env.sh /usr/local/share/claude-nix/env.sh
COPY sandbox-CLAUDE.md /usr/local/share/claude-nix/CLAUDE.md

# Managed memory: Claude Code loads /etc/claude-code/CLAUDE.md in every
# session. Living outside ~/.claude, it can't be hidden by a volume
# mounted there. Appended in case the base image ships one.
RUN install -d -m 0755 /etc/claude-code \
 && cat /usr/local/share/claude-nix/CLAUDE.md >> /etc/claude-code/CLAUDE.md

# Managed settings: the check gate's hooks (built below). Not
# ~/.claude/settings.json, which the agent kit writes when it creates a
# sandbox, and not a managed-settings.d drop-in, which the kit's Claude
# Code (2.1.306 on 2026-12-13) doesn't read. Stop if the base image
# starts shipping a managed-settings.json, rather than replace it.
RUN test ! -e /etc/claude-code/managed-settings.json
COPY managed-settings.json /etc/claude-code/managed-settings.json

# The base image points CLAUDE_ENV_FILE and BASH_ENV at this file, so
# it runs before every Bash command Claude executes.
RUN touch /etc/sandbox-persistent.sh \
 && echo '. /usr/local/share/claude-nix/env.sh' >> /etc/sandbox-persistent.sh

# --- user layer (agent, uid 1000) -------------------------------------
USER agent

# Pinned Nix release, so a rebuild doesn't silently change Nix.
# Renovate bumps it; override with --build-arg NIX_VERSION=...
# renovate: datasource=github-tags depName=NixOS/nix
ARG NIX_VERSION=2.36.0
ARG NIX_INSTALL_URL=https://releases.nixos.org/nix/nix-${NIX_VERSION}/install
RUN curl -fsSL "$NIX_INSTALL_URL" -o /tmp/install-nix \
 && sh /tmp/install-nix --no-daemon --no-channel-add --no-modify-profile \
 && rm /tmp/install-nix

ENV PATH=/home/agent/.nix-profile/bin:$PATH \
    # Use the system CA bundle so a CA injected by the sbx proxy is trusted.
    NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

COPY --chown=agent:agent direnv.toml /home/agent/.config/direnv/direnv.toml

# nixpkgs revision that `nixpkgs` resolves to in the sandbox: for
# direnv/nix-direnv, `nixpkgs#...`, and flake inputs `url = "nixpkgs"`
# when a project has no flake.lock yet (existing locks are unaffected).
# It replaces the global registry (see flake-registry in nix.conf); a
# user registry pin would be ignored when locking flake inputs. Renovate
# bumps it weekly to the head of nixpkgs-unstable (the channel revision).
# renovate: datasource=git-refs depName=nixpkgs packageName=https://github.com/NixOS/nixpkgs branch=nixpkgs-unstable
ARG NIXPKGS_REV=0239e8531fa85b5e6c75eb4bac462c20a9aae230
USER root
RUN printf '%s\n' \
      '{"version":2,"flakes":[{"from":{"type":"indirect","id":"nixpkgs"},' \
      "\"to\":{\"type\":\"github\",\"owner\":\"NixOS\",\"repo\":\"nixpkgs\",\"rev\":\"${NIXPKGS_REV}\"}}]}" \
      > /etc/nix/flake-registry.json
USER agent
RUN nix registry list \
 && nix registry list | grep -qxF "global flake:nixpkgs github:NixOS/nixpkgs/${NIXPKGS_REV}" \
 && nix profile add nixpkgs#direnv nixpkgs#nix-direnv nixpkgs#just \
 && echo 'source $HOME/.nix-profile/share/nix-direnv/direnvrc' \
      > /home/agent/.config/direnv/direnvrc \
 && echo 'eval "$(direnv hook bash)"' >> /home/agent/.bashrc \
 && nix store gc \
 && nix --version | grep -qF " ${NIX_VERSION}" \
 && nix --version && direnv version

# The check gate and skill packs from nix-config, the same ones the host
# uses: claude-check-gate blocks Claude from finishing until the
# project's check (`just check`, else `nix flake check`) passed on the
# final tree; claude-skills is Markdown-only plugins whose build rejects
# hooks, MCP servers and shell commands. The out-links are GC roots.
# Each pack is linked as a whole folder: Claude Code refuses a plugin
# whose files link outside it. ~/.claude/skills is left alone by sbx
# with skills.defaultMode=off (policy/README.md). Renovate bumps the pin
# weekly to the head of nix-config's main.
# renovate: datasource=git-refs depName=nix-config packageName=https://github.com/curantes/nix-config branch=main
ARG NIX_CONFIG_REV=954ed44be03917d93c3c69327bd884563cb869b7
# The gate's path is also in managed-settings.json, which runs it
# without BASH_ENV: it needs no dev shell, and loading one (env.sh) on
# every hook call could outlast the hook's timeout while it builds. just
# is installed above because the gate accepts only `just check` in a
# repository whose justfile has that recipe.
RUN share=/home/agent/.local/share/claude-nix \
 && nix build --out-link "$share/check-gate" \
      "github:curantes/nix-config/${NIX_CONFIG_REV}#claude-check-gate" \
 && nix build --out-link "$share/skills" \
      "github:curantes/nix-config/${NIX_CONFIG_REV}#claude-skills" \
 && install -d /home/agent/.claude/skills \
 && for pack in "$share"/skills/*/; do \
      pack=${pack%/} \
      && ln -s "$(readlink -f "$pack")" "/home/agent/.claude/skills/${pack##*/}"; \
    done \
 && ls -l /home/agent/.claude/skills
