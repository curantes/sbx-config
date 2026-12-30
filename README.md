# sbx-config

Configuration for [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/)
(`sbx`), which run coding agents in an isolated microVM: a hardened
baseline for sbx settings and network policy, and a kit that adds Nix
to Docker's Claude Code sandbox.

## Hardened baseline

Agents in these sandboxes run without permission prompts, so the
sandbox is the only boundary. [`policy/`](policy/) describes what still
crosses it and locks it down: sbx defaults that reach back to the host
(SSH agent, host browser, shared skills store, kits from anywhere), a
`deny-all` network policy that kits extend per sandbox, clone mode so
agents never write to your checkout, and narrow credentials. Run
`policy/apply.sh --dry-run` to see what it would change.

## Usage

[`bin/sbx-claude`](bin/sbx-claude) starts Claude for the repository
you're in, following the baseline:

    cd ~/src/project
    sbx-claude                       # create or resume the sandbox for this repo
    sbx-claude ~/src/other           # same for another directory
    sbx-claude -- --cpus 4 --memory 8g   # extra `sbx run` flags on creation
    sbx-claude --direct              # mount read-write instead of cloning
    sbx-claude --dry-run             # print the sbx command instead
    sbx-claude -p "fix the flaky test"   # headless: run, wait, print the fetch command

The workspace is the Git repository root. If a sandbox already uses it,
it's resumed whatever its name; otherwise a new one named
`claude-<repo>` is created in clone mode from Docker's Claude Code kit
plus the [`claude-nix`](claude-nix/) kit, both pinned by digest in the
script (`SBX_CLAUDE_WORKLOAD` and `SBX_CLAUDE_KIT` pick others). Outside
a Git repository it refuses unless you pass `--direct`. It needs `jq`.

Put it on your `PATH`, optionally with a short alias:

    ln -s ~/git/sbx-config/bin/sbx-claude ~/.local/bin/
    alias sc=sbx-claude              # in ~/.bashrc

With home-manager, package it instead, which also runs shellcheck at
build time:

```nix
# sbx-config: this repository as a flake input (flake = false)
home.packages = [
  (pkgs.writeShellApplication {
    name = "sbx-claude";
    runtimeInputs = [ pkgs.jq pkgs.git ];   # sbx comes from your PATH
    text = builtins.readFile "${sbx-config}/bin/sbx-claude";
  })
];
home.shellAliases.sc = "sbx-claude";
```

## Kits

| Kit | What it adds |
|---|---|
| [`claude-nix`](claude-nix/) | A mixin for Docker's Claude Code kit: single-user Nix (flakes), direnv and nix-direnv, so a project's `use flake` dev shell is on `PATH` for every command Claude runs; plus a check gate and skill packs. Published as `ghcr.io/curantes/claude-nix`. |

## Maintenance

Everything the kit's build pulls in is pinned, and so are the kits
`sbx-claude` creates sandboxes from;
[Renovate](https://docs.renovatebot.com/) (the hosted Mend app,
configured in [`.github/renovate.json5`](.github/renovate.json5))
keeps the pins current:

| Pin | Where | Tracked as | PRs | Automerge |
|---|---|---|---|---|
| Mixin build stage | `FROM` in `claude-nix.dockerfile` | Docker digest | Mondays | no: it builds the published mixin |
| Claude Code workload | `ARG WORKLOAD` in `claude-nix/test/Dockerfile` and `workload_pin` in `bin/sbx-claude`, bumped together | Docker tag + digest (custom regex managers) | Mondays | digest/patch |
| claude-nix kit | `kit_pin` in `bin/sbx-claude` | digest of `:main` (custom regex manager) | after each publish | yes |
| nixpkgs revision | `ARG NIXPKGS_REV` | head of `nixpkgs-unstable` (custom regex manager) | Mondays | yes |
| Dev shell and check tools (nixpkgs) | `flake.lock` | lock file maintenance (`nix` manager) | Mondays, apart from the kit's | yes |
| Nix release | `ARG NIX_VERSION` | `NixOS/nix` tags (`customManagers:dockerfileVersions`) | 3 days after release | patch only |
| Dockerfile frontend | `# syntax=` line | Docker digest | any time | no: it builds the published mixin |
| Kit frontend | `KIT_FRONTEND` in build.yml | Docker digest (custom regex manager) | Mondays | no: it builds the published mixin |
| GitHub Actions | workflows | commit SHA + version comment | Mondays, grouped | no: the publish job runs actions with write access |

The config extends the
[preset](https://github.com/curantes/.github/blob/main/renovate-config.json)
all my repositories share, itself based on `config:best-practices`;
automerge is decided here. Release-based updates wait 3 days
(`minimumReleaseAge`) so a bad release can be yanked first; digests and
nixpkgs commits have no release dates, so they don't wait. Mondays are in
Stockholm time. Pending updates are listed in the Dependency Dashboard
issue.

To track a new pin, put a `# renovate:` comment directly above its
`ARG`, in one of the forms the Dockerfiles already use:

    # renovate: datasource=github-tags depName=owner/repo
    ARG FOO_VERSION=1.2.3

    # renovate: datasource=docker
    ARG FOO_IMAGE=registry/image:tag@sha256:...

    # renovate: datasource=git-refs depName=name packageName=https://github.com/owner/repo branch=main
    ARG FOO_REV=<40-char commit>

Version ARGs must end in `_VERSION` to match
`customManagers:dockerfileVersions`.

### Development

[`flake.nix`](flake.nix) has a dev shell with the tools the scripts and
workflows use; with nix-direnv, run `direnv allow` once and then
`nix-direnv-reload`. Run `nix-direnv-reload` again, after reading the
diff, whenever `flake.nix` or `flake.lock` changes: on the host
[`.envrc`](.envrc) doesn't load such changes by itself, and it keeps
direnv's cache outside the repository, where an agent confined to the
repository can't change it.

`nix flake check` runs `shellcheck`, `actionlint`, `zizmor` (offline),
`renovate-config-validator` and [`bin/test`](bin/test). The validator has
no network there, so it doesn't notice a preset that doesn't exist. The
kit build and its smoke test need docker and run in CI.

[`bin/test/live.sh`](bin/test/live.sh) checks the real thing, which CI
can't: it creates a throwaway sandbox with `sbx-claude`, checks its
isolation, clone mode, network and kit, and removes it. Run it on the
host after an sbx update, a kit pin bump or a change to the baseline.

### Checks

`main` changes only by pull request, and its ruleset requires four checks
before anything merges, which is what makes automerge safe:

- **`claude-nix-mixin`** ([build.yml](.github/workflows/build.yml)):
  builds the kit, lays it over the pinned Claude Code workload
  ([`claude-nix/test/Dockerfile`](claude-nix/test/Dockerfile)), runs
  the descriptor's install hook and then
  [`claude-nix/test/smoke.sh`](claude-nix/test/smoke.sh). It fails, as
  sbx would, if the kit ships a file the workload already has. It tests
  the pinned workload only, which is the one `sbx-claude` uses.
- **`shellcheck`** (same workflow): lints the shell scripts.
- **`sbx-claude`** (same workflow): [`bin/test`](bin/test), with a fake
  `sbx`, including that both of the script's pins are digests and that
  its workload pin is the one the mixin is tested on; and that the
  pinned claude-nix kit is signed by build.yml on `main`. An older kit
  signed there passes too: this doesn't catch a rollback.
- **`flake-check`** ([flake.yml](.github/workflows/flake.yml)):
  `nix flake check`, and that the dev shell builds.

On `main`, unless nothing that goes into the kit changed since the commit
`:main` was built from (the **`kit-changed`** job; otherwise merging
each kit pin bump would publish again), the **`publish`** job then
pushes the kit that **`claude-nix-mixin`** tested, unchanged, to `ghcr.io/curantes/claude-nix` (`:sha-<commit>`, and `:main`
if the commit is still the head of `main`), for `linux/amd64` only, and
signs it with `sbx kit sign`, keyless, with the workflow's GitHub
identity (sbx ignores cosign's own signatures). The first push
creates the package as private: make it public once in its package
settings on GitHub, or sbx can't pull it.

Nobody can bypass the ruleset, admins included. It and the other
repository settings, such as the auto-merge Renovate needs, are declared
in [curantes/.github](https://github.com/curantes/.github): change them
there, not in the web UI.

## License

[Apache-2.0](LICENSE)
