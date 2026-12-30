# Hardened sbx baseline

    policy/apply.sh --dry-run     # show what would change
    policy/apply.sh               # apply settings, check the network policy

The script is idempotent: it compares each setting and host with the
current state, changes only what differs, and ends with the next steps
(daemon restart, recreating sandboxes). Written for sbx v0.54; needs
`jq`.

## Threat model

Agents in these sandboxes run without permission prompts (Claude Code's
"bypass permissions" mode), so the sandbox is the only boundary. Assume
that anything a sandbox can reach, a prompt-injected agent will use:
instructions can hide in a README, an issue, a dependency or a web page.

What still crosses the microVM boundary, and how this setup limits it:

| Path | Risk | Control | Friction |
|---|---|---|---|
| Host workspace, mounted read-write by default | Files that later **run on your host**: `.git/hooks/*` and `.git/config` (invisible in `git diff`), `.claude/settings.json` hooks, `.envrc`, `Makefile`, `.vscode/tasks.json`, `package.json` scripts | [Clone mode](#work-in-clone-mode) | Low: review and merge through `git fetch` |
| Credentials the proxy injects | A broad GitHub token lets the agent push to all your repos, including workflow files | [No GitHub token in the sandbox](#secrets), or a narrow one per sandbox | None to low |
| Network egress | Exfiltration and downloads; `balanced` allows ~200 hosts incl. `**.amazonaws.com`, `**.googleapis.com` | [`deny-all` + allowlists](#network-policy) | Medium: add hosts as `sbx policy log` shows them |
| Host browser | Opens any URL in your logged-in browser | `browser.enabled=false` | One toggle per `/login` |
| Host SSH agent | Signs as you wherever your keys work | `ssh.agentForwardingEnabled=false` | Push from the host instead |
| Shared skills store, kits | Instructions or root install steps shared across sandboxes | `skills.defaultMode=off`, [kits from Docker's namespaces only](#kit-sources) | None |
| Local MCP servers | Run on the host with your permissions | Register none (`sbx mcp ls`) | None |
| A `/login` token (Pro/Max) | Stored inside the sandbox, so code there can read it | `deny-all` limits where it can go; recreate sandboxes regularly | Re-login per sandbox |

Inside the VM the agent has sudo and its changes persist across
restarts. Prefer short-lived sandboxes (`--rm` for one-off tasks) and
recreate long-lived ones regularly.

## Settings

| Setting | Baseline | Default | Why |
|---|---|---|---|
| `ssh.agentForwardingEnabled` | `false` | `true` | Code in a sandbox could otherwise sign with your host SSH keys. Needs `sbx daemon restart`. |
| `browser.enabled` | `false` | `true` | Code in a sandbox could otherwise open URLs in your host browser. `--browser` keeps it on; see [Pro/Max login](#promax-login). |
| `skills.defaultMode` | `off` | `readonly` | Don't mount the host's shared agent skills store. Pass `--skills readonly` to a sandbox that needs it. |
| `kit.allowedSources` | `["docker.io/sbx/","dhi.io/","ghcr.io/curantes/claude-nix"]` | `["docker.io/","dhi.io/"]` | Kits run install steps as root; accept them only from Docker's own namespaces and this repository's claude-nix mixin, not from any Docker Hub repository. See [Kit sources](#kit-sources). |
| `kit.requireSignature` | `false` | `false` | sbx v0.54 can't verify the signatures on Docker's agent kits, so `true` blocks every agent. See [Kit sources](#kit-sources). |
| `kit.allowLocalKits` | `false` | `true` | Only kits from allowed remote sources. `--allow-local-kits` keeps local kits while you develop one. |
| `clipboard.imagePaste` | `false` | `false` | Sandboxes can't read the host clipboard. |
| `claude.remoteControl` | `false` | `false` | No separate session token for Claude Code's `/remote-control`. |
| `diagnostics.autoUpload` | `no` | unset | Never upload diagnostics bundles automatically. |

Settings apply to sandboxes created afterwards; recreate existing ones.

## Kit sources

Since sbx v0.54, `sbx run claude` no longer uses a built-in agent: it
installs the kit `docker.io/sbx/claude`, as root, like any other kit.
With `kit.requireSignature=true` that fails:

    kit.requireSignature=true and no trusted signature was found ...
    oci://docker.io/sbx/claude:latest is not signed

The kit is signed, with Docker's [Hardened Images
key](https://registry.scout.docker.com/keyring/dhi/latest.pub), but in
the legacy cosign format; sbx only reads the Sigstore bundles that
`sbx kit sign` attaches (referrer type
`application/vnd.docker.sandbox.kit.signature.v1`), so no
`kit.trustedSigners` entry helps (`sbx kit verify --key` says the same).
Some agent kits, like `docker.io/sbx/codex`, aren't signed at all
(checked 2026-12-06).

So the baseline turns the signature requirement off and narrows
`kit.allowedSources` instead: by default sbx installs kits from any
repository on Docker Hub, which anyone can push to; the baseline accepts
only Docker's `sbx` namespace and its Hardened Images registry, plus
`ghcr.io/curantes/claude-nix`, the
[claude-nix mixin](../claude-nix/README.md#mixin-prototype) this
repository's CI publishes (that repository only, not every
`ghcr.io/curantes/` package: sbx matches entries at path-segment
boundaries, so `claude-nix` doesn't cover `claude-nixos`). Trust then
rests on those registry accounts rather than a signature that sbx
checks. To use a kit from elsewhere, add its prefix to the list (and to
`apply.sh`, or the next run reverts it):

    sbx settings set kit.allowedSources '["docker.io/sbx/","dhi.io/","ghcr.io/curantes/claude-nix","ghcr.io/myorg/"]'

The mixin is signed anyway, keyless, with `sbx kit sign` by the
workflow that publishes it, so turning signatures back on needs only a
`kit.trustedSigners` entry for that identity, next to Docker's default
one (kits published before this used cosign and don't verify):

    sbx kit verify ghcr.io/curantes/claude-nix:main \
      --certificate-identity https://github.com/curantes/sbx-config/.github/workflows/build.yml@refs/heads/main \
      --certificate-oidc-issuer https://token.actions.githubusercontent.com

Turn `kit.requireSignature` back on once Docker's agent kits verify:

    sbx kit verify --certificate-identity-regexp '^.*@docker\.com$' \
      --certificate-oidc-issuer https://accounts.google.com docker.io/sbx/claude:latest

## Work in clone mode

Create sandboxes with `--clone`. Your repository is mounted read-only,
and the agent commits to a private clone inside the VM. sbx adds a
`sandbox-<name>` remote to your host repository, so you review the work
before any of it reaches your checkout:

    sbx run --clone --name myproj claude .
    # ask the agent to work on a branch and commit, then on the host:
    git fetch --no-tags sandbox-myproj
    git diff refs/heads/main...refs/remotes/sandbox-myproj/<branch>
    git merge refs/remotes/sandbox-myproj/<branch>   # or check it out, push, open a PR

Fetching never transfers hooks or other `.git` contents, but without
`--no-tags` it also brings in the agent's tags, and Git prefers a tag to
a branch of the same name: with a tag `main` on one of the agent's
commits, `git diff main...` hides everything up to that commit, and the
merge still brings it in. The full `refs/` names always mean the
branches. If Git warns that a `refname ... is ambiguous`, look for such
a tag with `git tag`.

Still review the diff: merged code runs on your host when you build or
test it. The remote only works while the sandbox runs, and `sbx rm`
drops unfetched work.

Clone mode needs a Git repository (the main checkout, not a linked
worktree). Use direct mode, without `--clone`, only when you need edits
live in your working tree. Afterwards check what the agent could have
planted, **before running any Git command there**, or opening it in an
editor or a shell whose prompt runs Git: even `git status` runs commands
set in `.git/config` (`core.fsmonitor`, filters), or in a submodule's.
From outside the directory, print every Git config, active hook and
`.git` pointer file (`cat -v` shows hidden control characters):

    find ~/src/project \( -path '*/.git/*' \( -name 'config*' -o -path '*/hooks/*' \) \
      -o -name .git \) ! -type d ! -name '*.sample' -exec tail -v -n +1 {} + | cat -v

Then look at `git status`, and at changes under `.claude/` before you
start Claude Code there.

## Network policy

Kits bring the hosts they need as rules for their own sandboxes only:
the Claude Code kit its Anthropic hosts, the
[claude-nix kit](../claude-nix/README.md#network) the Nix cache and
GitHub. So the global policy needs no allow rules of its own, and the
gain comes from switching it from `balanced` to `deny-all`. That
requires resetting the policy, which **removes all local rules**,
including ones you added yourself, so it's a manual step:

    sbx policy ls --wide --source local   # note rules you added and want to keep
    sbx policy reset
    sbx policy init deny-all
    sbx policy allow network <host>       # your own additions

The claude-nix template that the kit replaced needed its hosts in the
global policy (earlier versions of `apply.sh` added them). `apply.sh`
reports them if they're still there, with the command that removes
them.

When something fails because a host is blocked, find it and allow only
what you trust (`--sandbox <name>` keeps a rule to one sandbox):

    sbx policy log <sandbox> --limit 50

With Nix most packages come from `cache.nixos.org`. Building one that
isn't cached fetches its sources from upstream hosts, and language
package managers (npm, PyPI, crates.io) need their registries added.

## Secrets

Sandboxes get no GitHub credentials: in clone mode you fetch their
commits, review them, and push from the host. `apply.sh` lists any
GitHub secret it finds (global or per sandbox) as a warning. If an
agent really must push branches or open pull requests itself, give that
one sandbox a
[fine-grained token](https://github.com/settings/personal-access-tokens)
limited to the repositories involved, with *Contents* and *Pull
requests* read/write and no *Workflows* permission:

    sbx secret set github --sandbox myproj      # paste the token

Don't use `gh auth token`: it carries your full `repo`, `workflow` and
`gist` scopes for every repository you can access.

For API keys, prefer secrets the proxy injects and fetch them on the
host when needed:

    sbx secret set anthropic --ref 'op://Private/Anthropic/api-key'

### Pro/Max login

`/login` stores its token inside the sandbox (see above) and needs the
host browser for the OAuth redirect. Turn it on just for the login:

    sbx settings set browser.enabled true
    # run /login in the new sandbox and finish it in the browser
    sbx settings set browser.enabled false

## Applying it from home-manager

Keep machine-specific choices (secrets, extra hosts, `--browser`) out
of this repository. For example, run the script from a home-manager
activation step with this repository as a flake input, and add your own
`sbx secret set` and `sbx policy allow` commands next to it.
