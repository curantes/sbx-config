# claude-nix sbx template

Claude Code in Docker Sandboxes with single-user Nix (flakes enabled),
direnv and nix-direnv. If a project has `.envrc` containing `use flake`,
its dev shell is loaded before every command Claude runs.

## Build

    ./build.sh                     # docker or podman → sbx template load

Requires [`sbx`](https://docs.docker.com/ai/sandboxes/) and docker or
podman (`ENGINE=docker|podman` to choose). `build.sh` loads only the
image it just built into sbx and stops if the tag points elsewhere.

The base image (by digest), the Nix release and the nixpkgs revision
are pinned in the Dockerfile and kept current by Renovate (see the
[repository README](../README.md#maintenance)), so a plain `./build.sh`
is reproducible. To try other versions locally, override them:

    ./build.sh --build-arg BASE_IMAGE=docker.io/docker/sandbox-templates:claude-code@sha256:<digest>
    ./build.sh --build-arg NIXPKGS_REV=$(curl -fsSL https://channels.nixos.org/nixpkgs-unstable/git-revision)
    ./build.sh --build-arg NIX_VERSION=<version>

## Test

CI runs [`test/smoke.sh`](test/smoke.sh) in the built image: it checks
the Claude instructions file, builds a flake dev shell and runs a tool
from it in a nested bash, then breaks the flake and expects the
`claude-nix:` warning. To run it locally after `./build.sh` (docker or
podman, same arguments):

    docker run --rm --entrypoint bash -v "$PWD/test:/test:ro" \
      -e BASH_ENV=/etc/sandbox-persistent.sh \
      localhost/claude-nix:latest /test/smoke.sh

## Mixin (prototype)

The same setup as a [v3 kit](https://docs.docker.com/ai/sandboxes/customize/author/)
mixin on Docker's own Claude Code workload (`docker.io/sbx/claude`),
which would replace the template: [`claude-nix.yaml`](claude-nix.yaml)
is the descriptor (network policy, one install hook) and
[`claude-nix.dockerfile`](claude-nix.dockerfile) builds the files it
lays over the workload: `/nix`, the Nix profile, direnv config, check
gate and skill packs in `~agent`, and `/etc/nix`, `/etc/claude-code` and
[`nix-env.sh`](nix-env.sh) with `env.sh`.

CI publishes it from `main` as `ghcr.io/curantes/claude-nix` (`:main`
and `:sha-<commit>`, `linux/amd64` only), signed by the workflow (see the
[repository README](../README.md#checks)); the baseline allows that
source:

    cd ~/src/project                         # a repository with no sandbox yet
    SBX_CLAUDE_KIT=ghcr.io/curantes/claude-nix:main sbx-claude
    sbx exec -i claude-project env BASH_ENV=/etc/sandbox-persistent.sh \
      bash -s < ~/git/sbx-config/claude-nix/test/smoke.sh
    sbx-claude -p "run nix --version and just --version"   # exits 1 if the gate didn't run

To try local changes, let sbx build it from this directory, which
needs local kits allowed:

    ../policy/apply.sh --allow-local-kits
    SBX_CLAUDE_KIT=~/git/sbx-config/claude-nix sbx-claude

sbx doesn't rebuild an existing sandbox: after changing the mixin,
`sbx rm` it and create it again.

CI's `claude-nix-mixin` job runs the same smoke test without sbx: it
lays the mixin over the pinned workload with
[`test/Dockerfile`](test/Dockerfile) and runs the install hook itself.

Tested 2026-12-13 with sbx v0.55.0: `smoke.sh` passes in a sandbox from
`claude` plus this mixin, and `sbx-claude -p` finds that the gate ran.
sbx accepted the descriptor and the `user: agent` install hook, and the
overlay kept its owners (`/nix` and the links in `~agent` belong to
agent).

### Gaps

What the mixin can't do the template's way, found so far:

- **Shell setup needs an install hook.** The workload ships
  `/etc/sandbox-persistent.sh` (its `BASH_ENV` and `CLAUDE_ENV_FILE`),
  and a mixin file at the same path would fail sandbox creation. The
  hook appends `nix-env.sh` (Nix on `PATH`, which the template sets in
  its image `ENV`) and `env.sh` to it, and direnv's hook to
  `~/.bashrc`.
- **Its network policy is untested** while `policy/allow/claude-nix.txt`
  is in the global policy, which already allows the same hosts.
- **`/etc/claude-code` must stay the mixin's.** The workload ships no
  `CLAUDE.md` or `managed-settings.json` there today (checked
  2026-12-13); if it starts to, the overlay collides and creation fails.
  The template appends to the first and stops its build on the second.
- **`/usr` may become root's.** The kit frontend packs the descriptor
  into the kit under `/usr/share/sandbox/kit/claude-nix/`, with
  root-owned parents, while the workload's `/usr` is the agent's. If
  sbx gives a directory in both the mixin's owner, a sandbox's `/usr`
  is root's (its `/usr/local` stays the agent's); smoke.sh passes
  either way. CI's collision check skips these parents.

## Allow Nix network access (once)

The hosts Nix needs inside the sandbox are listed in
[`policy/allow/claude-nix.txt`](../policy/allow/claude-nix.txt). Add
them, together with the hardened sbx settings, with:

    ../policy/apply.sh

If the global network policy isn't initialized yet, the script tells
you so; start with `sbx policy init deny-all` (or `balanced`). See the
[policy README](../policy/README.md) for what the baseline changes and
why.

## Authenticate Claude

**Work: use an API key stored as an sbx secret.** The sbx proxy adds
the key to API requests on the host side, so it never enters the
sandbox, where any code Claude runs (a flake, a build script) could
read it. It applies to all sandboxes and survives `sbx rm`:

    sbx secret set anthropic                          # prompts for the key
    sbx secret set anthropic --command '<fetch-key>'  # or fetch it on the host

Set it before `sbx run`; restart an already running sandbox
(`sbx stop <name>`, then `sbx run …`) so the proxy picks it up.

**Personal Pro/Max account: run `/login` inside the session.** Usage
counts against your plan instead of per-token billing, but the login
token is stored inside the sandbox (readable by code running there)
and is lost on `sbx rm`, so you log in again for each new sandbox.
The login needs the host browser, which the hardened baseline turns
off; enable it just for the login:

    sbx settings set browser.enabled true    # then /login in the sandbox
    sbx settings set browser.enabled false

Keep such sandboxes short-lived, and prefer an API key for work or
shared accounts.

## Run

Claude runs without permission prompts in the sandbox, so use clone
mode: your repository is mounted read-only, Claude commits to a clone
inside the sandbox, and you fetch and review its work before it reaches
your checkout (see [Work in clone mode](../policy/README.md#work-in-clone-mode)):

    cd ~/src/project
    sbx-claude                               # create or resume this repo's sandbox
    git fetch sandbox-claude-project         # on the host, when Claude has committed

[`sbx-claude`](../bin/sbx-claude) (see the
[repository README](../README.md#usage)) runs, for a new sandbox:

    sbx run --name claude-project --pull never --template localhost/claude-nix:latest --clone claude ~/src/project

and `sbx run --name <name>` for one that already uses the repository.

For a task that needs no conversation, run it headless:

    sbx-claude -p "make the tests pass on main"
    echo "longer prompt" | sbx-claude -p -

It creates the sandbox if needed, runs `claude -p` there without
permission prompts (the check gate still applies), waits for it, exits
with Claude's status, and prints the `git fetch` command for its work.
If the gate didn't run in that session (its hooks weren't loaded), it
says so and exits 1, so unchecked work can't pass as checked.

Use `sbx-claude --direct` only when you need Claude's edits live in
your working tree; then check `.git/hooks` and `.claude/` afterwards.

`--template` only applies when creating a sandbox. Resume an existing
one (keeping its `/login` and dev-shell cache) by name:

    sbx run --name <name>

A sandbox keeps the image it was created from; after a rebuild,
`sbx rm <name>` and create it again to pick up the new template.

## In the sandbox

- `sandbox-CLAUDE.md` is installed as `/etc/claude-code/CLAUDE.md`, so
  Claude knows the dev shell loads automatically and doesn't reach for
  `nix develop`. (It isn't named `CLAUDE.md` here so it doesn't apply to
  sessions editing this template on the host.)
- Changes to the flake take effect on Claude's next command; no
  restart or `direnv reload` needed. The dev shell is evaluated once per
  command (nix-direnv's cache keeps that to a fraction of a second, and
  the first command after a change may build), and nested shells reuse
  it.
- If the flake fails to evaluate, nix-direnv silently falls back to the
  previous dev shell. `env.sh` detects that and prints a `claude-nix:`
  warning with the Nix error before the command's output, once per
  command, so a broken flake doesn't look like "command not found".
- The check gate and skill packs come from
  [nix-config](https://github.com/curantes/nix-config), pinned by
  `NIX_CONFIG_REV` (bumped weekly by Renovate), the same ones the host
  uses. The gate's hooks are in `/etc/claude-code/managed-settings.json`
  (the agent kit's Claude Code doesn't read `managed-settings.d`, and
  the kit writes `~/.claude/settings.json` itself): Claude can't
  finish while changed files haven't passed the project's check (`just
  check`, else `nix flake check`); Markdown-only changes are exempt, and
  after three blocks on the same tree it only warns, so a headless run
  can't loop forever. The packs (`/mattpocock-skills:…`,
  `/superpowers:…`) are linked into `~/.claude/skills`, which sbx leaves
  alone with `skills.defaultMode=off`. Both are guidance for Claude, not
  a boundary: it has sudo in the sandbox.

## Security model

The Docker Sandboxes microVM is the isolation boundary. Inside it the
template deliberately trades safety checks for convenience, so the
following settings are **only** reasonable there; don't copy them to
your own machine:

- `direnv.toml` whitelists `/`: every `.envrc` runs automatically,
  without `direnv allow`. Opening an untrusted project runs its
  `.envrc` and flake in the sandbox.
- `nix.conf` sets `sandbox = false`, since Nix's build sandbox needs
  user namespaces the microVM may not provide. Builds can see the rest
  of the sandbox filesystem and its network.
- `accept-flake-config = false` stays on, so a flake can't add its own
  substituters or Nix settings.

Anything Claude or a project's code can read inside the sandbox
(including a `/login` token) should be treated as exposed to that
code. Network access is limited by the sbx policy; see the
[hardened baseline](../policy/README.md).

## Verify inside the sandbox

Ask Claude to run `nix --version` and `direnv status`, then
`which <tool>` for a tool that only exists in the project's dev shell.
