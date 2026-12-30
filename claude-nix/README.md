# claude-nix kit

Claude Code in Docker Sandboxes with single-user Nix (flakes enabled),
direnv and nix-direnv. If a project has `.envrc` containing `use flake`,
its dev shell is loaded before every command Claude runs.

It's a [v3 kit](https://docs.docker.com/ai/sandboxes/customize/author/)
mixin on Docker's own Claude Code workload (`docker.io/sbx/claude`):
[`claude-nix.yaml`](claude-nix.yaml) is the descriptor (network policy,
one install hook) and [`claude-nix.dockerfile`](claude-nix.dockerfile)
builds the files it lays over the workload: `/nix`, the Nix profile,
direnv config, check gate and skill packs in `~agent`, and `/etc/nix`,
`/etc/claude-code` and [`nix-env.sh`](nix-env.sh) with `env.sh` in
`/opt/claude-nix`.

CI publishes it from `main` as `ghcr.io/curantes/claude-nix` (`:main`
and `:sha-<commit>`, `linux/amd64` only), signed with `sbx kit sign` by
the workflow (see the [repository README](../README.md#checks)). The
[baseline](../policy/README.md) accepts kits from that source.

## Network

The kit allows the hosts Nix needs (`cache.nixos.org`,
`tarballs.nixos.org`, and GitHub for nixpkgs and other flake inputs)
for its own sandboxes only, so the global policy can stay `deny-all`.
The Claude Code workload allows its Anthropic hosts the same way. If
you used the claude-nix template before this kit, its hosts are still
in your global policy; `../policy/apply.sh` tells you how to remove
them.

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
    git fetch --no-tags sandbox-claude-project   # on the host, when Claude has committed

[`sbx-claude`](../bin/sbx-claude) (see the
[repository README](../README.md#usage)) runs, for a new sandbox:

    sbx run --name claude-project --kit ghcr.io/curantes/claude-nix:main@sha256:<digest> \
      --clone docker.io/sbx/claude:<version>@sha256:<digest> ~/src/project

with both kits pinned in the script (Renovate bumps them), and
`sbx run --name <name>` for one that already uses the repository.

For a task that needs no conversation, run it headless:

    sbx-claude -p "make the tests pass on main"
    echo "longer prompt" | sbx-claude -p -

It creates the sandbox if needed, runs `claude -p` there without
permission prompts (the check gate still applies), waits for it, exits
with Claude's status, and prints the `git fetch` command for its work.
If the gate didn't run in that session (its hooks weren't loaded), it
says so and exits 1, so unchecked work can't pass as checked; a sandbox
with no gate at all gets a warning.

Use `sbx-claude --direct` only when you need Claude's edits live in
your working tree. Afterwards, check `.git/config` and `.git/hooks`
before running Git there, and `.claude/` before starting Claude Code
(see [Work in clone mode](../policy/README.md#work-in-clone-mode)).

A sandbox keeps the kits it was created from. To pick up newer ones
(after pulling a pin bump), `sbx rm <name>` and create it again; you
lose its `/login` and dev-shell cache.

## In the sandbox

- `sandbox-CLAUDE.md` is installed as `/etc/claude-code/CLAUDE.md`, so
  Claude knows the dev shell loads automatically and doesn't reach for
  `nix develop`. (It isn't named `CLAUDE.md` here so it doesn't apply to
  sessions editing this kit on the host.)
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
  (the workload's Claude Code doesn't read `managed-settings.d`, and
  the workload writes `~/.claude/settings.json` itself): Claude can't
  finish while changed files haven't passed the project's check (`just
  check`, else `nix flake check`); Markdown-only changes are exempt, and
  after three blocks on the same tree it only warns, so a headless run
  can't loop forever. The packs (such as `/mattpocock-skills:…`) are
  linked into `~/.claude/skills`, which sbx leaves alone with
  `skills.defaultMode=off`. Both are guidance for Claude, not a
  boundary: it has sudo in the sandbox.

## Security model

The Docker Sandboxes microVM is the isolation boundary. Inside it the
kit deliberately trades safety checks for convenience, so the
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

## Develop

The pins (build stage image, Nix release, nixpkgs revision, nix-config)
are in `claude-nix.dockerfile` and kept current by Renovate (see the
[repository README](../README.md#maintenance)).

CI's `claude-nix-mixin` job tests every change without sbx: it builds
the kit, lays it over the pinned workload with
[`test/Dockerfile`](test/Dockerfile) (failing, as sbx would, on a file
both ship), runs the install hook and then
[`test/smoke.sh`](test/smoke.sh). The smoke test checks the Claude
instructions file and the check gate, builds a flake dev shell and runs
a tool from it in a nested bash, then breaks the flake and expects the
`claude-nix:` warning. Run it in a real sandbox with:

    sbx exec -i claude-project env BASH_ENV=/etc/sandbox-persistent.sh \
      bash -s < ~/git/sbx-config/claude-nix/test/smoke.sh
    sbx-claude -p "run nix --version and just --version"   # exits 1 if the gate didn't run

To try local changes before CI publishes them, let sbx build the kit
from this directory, which needs local kits allowed (turn that off
again with a plain `../policy/apply.sh`). Such a sandbox got none of
the kit's network rules in a test (see below), so allow Nix's hosts
for it alone:

    ../policy/apply.sh --allow-local-kits
    SBX_CLAUDE_KIT=~/git/sbx-config/claude-nix sbx-claude
    sbx policy allow network --sandbox claude-project \
      cache.nixos.org,tarballs.nixos.org,github.com,api.github.com,codeload.github.com,objects.githubusercontent.com

### Differences from a plain image

What the kit can't do the way the claude-nix template (a full image,
replaced by this kit) did:

- **Shell setup needs an install hook.** The workload ships
  `/etc/sandbox-persistent.sh` (its `BASH_ENV` and `CLAUDE_ENV_FILE`),
  and a mixin file at the same path would fail sandbox creation. The
  hook appends `nix-env.sh` (Nix on `PATH`) and `env.sh` to it, and
  direnv's hook to `~/.bashrc`.
- **`/etc/claude-code` must stay the kit's.** The workload ships no
  `CLAUDE.md` or `managed-settings.json` there today (checked
  2026-12-13); if it starts to, the overlay collides and creation fails.
- **`/usr` is root's in a sandbox.** The kit frontend packs the
  descriptor into the kit under `/usr/share/sandbox/kit/claude-nix/`,
  with root-owned parents, while the workload's `/usr` is the agent's;
  sbx gives a directory in both the mixin's owner. `/usr/local` stays
  the agent's (checked 2026-12-15). Nothing depends on it, and CI's
  collision check skips these parents.
- **A kit built from this directory got no network rules** in a test
  on 2026-12-13 (sbx v0.55.0), unlike the published kit: allow its
  hosts for that sandbox by hand, as above.

## Verify inside the sandbox

Ask Claude to run `nix --version` and `direnv status`, then
`which <tool>` for a tool that only exists in the project's dev shell.
