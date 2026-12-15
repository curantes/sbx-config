# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
#
# CI's stand-in for a sandbox from Docker's Claude Code kit plus the
# claude-nix mixin: the mixin's files laid over the pinned workload, as
# sbx lays them. Build the mixin first and pass it as a named context:
#
#   docker buildx build -f claude-nix/claude-nix.yaml \
#     --output type=oci,tar=false,dest=/tmp/kit claude-nix
#   docker buildx build --load --build-context mixin=oci-layout:///tmp/kit@<digest> \
#     claude-nix/test
#
# sbx would then run the descriptor's install hook; CI runs it before
# smoke.sh (.github/workflows/build.yml).

# The workload the mixin is tested on. Renovate bumps it weekly.
# renovate: datasource=docker
ARG WORKLOAD=docker.io/sbx/claude:2.1.346@sha256:43defa8b9fd58a36ce00f90868fe5c95c0c3afab466c21a29fea76f8c046bd46
FROM ${WORKLOAD}

# sbx refuses a mixin file at a path the workload already has, and a
# directory in both takes the mixin's owner: fail here the same way,
# instead of letting the copy below overwrite it. Lists every problem
# before failing.
#
# The kit frontend adds the descriptor under /usr/share/sandbox/kit/,
# in root's directories, while the workload's /usr is the agent's: the
# owners of those parents are the frontend's, not the mixin's, so they
# aren't checked (README.md, "Gaps").
USER root
RUN --mount=type=bind,from=mixin,target=/mixin \
    cd /mixin && find . -mindepth 1 | { \
      bad=0; \
      while IFS= read -r f; do \
        p=${f#.}; \
        if [ -d "$f" ] && [ ! -L "$f" ]; then \
          case $p in /usr | /usr/share | /usr/share/sandbox | /usr/share/sandbox/kit) own=no ;; *) own=yes ;; esac; \
          if [ -L "$p" ] || { [ -e "$p" ] && [ ! -d "$p" ]; }; then \
            echo "mixin directory collides with a workload file or link: $p" >&2; bad=1; \
          elif [ "$own" = yes ] && [ -e "$p" ] && [ "$(stat -c %u:%g "$f")" != "$(stat -c %u:%g "$p")" ]; then \
            echo "mixin directory $p: owner $(stat -c %u:%g "$f"), workload's $(stat -c %u:%g "$p")" >&2; bad=1; \
          fi; \
        elif [ -e "$p" ] || [ -L "$p" ]; then \
          echo "mixin file collides with the workload: $p" >&2; bad=1; \
        fi; \
      done; \
      exit "$bad"; \
    }
COPY --from=mixin / /
USER 1000
