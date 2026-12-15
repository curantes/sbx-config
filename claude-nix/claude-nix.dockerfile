# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# The claude-nix v3 mixin's files (descriptor: claude-nix.yaml). Built
# on its own base, then copied onto scratch: sbx lays these files over
# the workload's (docker.io/sbx/claude), owners included. Same contents
# as the template's Dockerfile, but as an overlay:
#
#   /nix                          single-user store, owned by agent
#   /home/agent/.nix-profile ...  Nix profile, direnv config, the check
#                                 gate and skill-pack links (agent)
#   /etc/nix                      nix.conf, the nixpkgs registry pin
#   /etc/claude-code              managed CLAUDE.md and settings (gate)
#   /opt/claude-nix               nix-env.sh and env.sh
#
# No file the workload already ships: a collision fails sandbox
# creation. A directory in both must have the workload's owner (the
# workload's /usr/local is the agent's, hence /opt, which is root's). Hooking into /etc/sandbox-persistent.sh, which the workload
# owns, is left to the descriptor's install hook.
#
# The pins below match the template's Dockerfile; Renovate bumps both.
FROM docker.io/library/debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS build

# An agent user (uid 1000) with an empty home: whatever ends up in it
# is what the overlay ships there.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git xz-utils \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 1000 --user-group --no-create-home --home-dir /home/agent \
      --shell /bin/bash agent \
 && install -d -m 0755 -o agent -g agent /home/agent /nix \
 && install -d -m 0755 /etc/nix

COPY nix.conf /etc/nix/nix.conf

# See the template's Dockerfile for why the pin replaces the global
# registry. Renovate bumps it weekly to the head of nixpkgs-unstable.
# renovate: datasource=git-refs depName=nixpkgs packageName=https://github.com/NixOS/nixpkgs branch=nixpkgs-unstable
ARG NIXPKGS_REV=5845f98838c97f955775009bea141c8e442b692c
RUN printf '%s\n' \
      '{"version":2,"flakes":[{"from":{"type":"indirect","id":"nixpkgs"},' \
      "\"to\":{\"type\":\"github\",\"owner\":\"NixOS\",\"repo\":\"nixpkgs\",\"rev\":\"${NIXPKGS_REV}\"}}]}" \
      > /etc/nix/flake-registry.json

USER agent

# renovate: datasource=github-tags depName=NixOS/nix
ARG NIX_VERSION=2.36.0
ARG NIX_INSTALL_URL=https://releases.nixos.org/nix/nix-${NIX_VERSION}/install
RUN curl -fsSL "$NIX_INSTALL_URL" -o /tmp/install-nix \
 && sh /tmp/install-nix --no-daemon --no-channel-add --no-modify-profile \
 && rm /tmp/install-nix

ENV PATH=/home/agent/.nix-profile/bin:$PATH \
    NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt

COPY --chown=agent:agent direnv.toml /home/agent/.config/direnv/direnv.toml

RUN nix registry list | grep -qxF "global flake:nixpkgs github:NixOS/nixpkgs/${NIXPKGS_REV}" \
 && nix profile add nixpkgs#direnv nixpkgs#nix-direnv nixpkgs#just \
 && echo 'source $HOME/.nix-profile/share/nix-direnv/direnvrc' \
      > /home/agent/.config/direnv/direnvrc

# The check gate and skill packs, as in the template (same paths, which
# managed-settings.json and sbx-claude expect).
# renovate: datasource=git-refs depName=nix-config packageName=https://github.com/curantes/nix-config branch=main
ARG NIX_CONFIG_REV=954ed44be03917d93c3c69327bd884563cb869b7
RUN share=/home/agent/.local/share/claude-nix \
 && install -d "$share" /home/agent/.claude/skills \
 && nix build --out-link "$share/check-gate" \
      "github:curantes/nix-config/${NIX_CONFIG_REV}#claude-check-gate" \
 && nix build --out-link "$share/skills" \
      "github:curantes/nix-config/${NIX_CONFIG_REV}#claude-skills" \
 && for pack in "$share"/skills/*/; do \
      pack=${pack%/} \
      && ln -s "$(readlink -f "$pack")" "/home/agent/.claude/skills/${pack##*/}"; \
    done \
 && nix store gc \
 && rm -rf /home/agent/.cache \
 && nix --version | grep -qF " ${NIX_VERSION}" \
 && direnv version && just --version \
 && ls -l /home/agent/.claude/skills

# Assemble the overlay. /out's own metadata becomes the overlay's root,
# so it and everything outside /nix and /home/agent is root-owned.
USER root
COPY sandbox-CLAUDE.md /out/etc/claude-code/CLAUDE.md
COPY managed-settings.json /out/etc/claude-code/managed-settings.json
COPY env.sh nix-env.sh /out/opt/claude-nix/
RUN install -d -m 0755 /out/home \
 && cp -a /nix /out/nix \
 && cp -a /home/agent /out/home/agent \
 && cp -a /etc/nix /out/etc/nix \
 && chown 0:0 /out /out/home \
 && chown -R 0:0 /out/etc /out/opt \
 && chmod 0755 /out /out/home \
 && chmod 0644 /out/etc/claude-code/* /out/opt/claude-nix/* \
 # Files the workload ships in the agent's home would collide.
 && for f in .bashrc .bash_profile .profile .claude.json .cache .docker .local/bin; do \
      test ! -e "/out/home/agent/$f" || { echo "overlay ships ~/$f" >&2; exit 1; }; \
    done \
 && find /out -maxdepth 4 -not -path '/out/nix/*' | sort

FROM scratch
COPY --from=build /out /
