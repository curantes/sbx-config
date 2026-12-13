# Nix sandbox (claude-nix)

You are in a throwaway Docker sandbox with single-user Nix (flakes
enabled), direnv and nix-direnv.

- If the project has an `.envrc` (usually `use flake`), its dev shell is
  loaded automatically before every shell command. Run tools directly;
  don't wrap commands in `nix develop`, `nix-shell` or `direnv exec`.
- To give the project a tool, add it to the dev shell in `flake.nix`
  (e.g. `packages = [ pkgs.foo ];`). The next command picks it up; the
  first one after a change may take a while to build.
- If the dev shell fails to load, commands print a `claude-nix:` warning
  with the Nix error and run with the previous environment. Fix the
  flake before relying on newly added tools.
- For a one-off tool the project doesn't need, use
  `nix run nixpkgs#foo -- args` or `nix shell nixpkgs#foo -c foo args`.
  `nixpkgs` is pinned to a fixed revision. Prefer Nix over apt-get.
- Network access is limited by the sandbox policy. A download failing
  with a connection or proxy error is most likely blocked by it: report
  the host to the user instead of working around it.
- In clone mode (`/run/sandbox/source` exists) you work on a private
  clone; the user fetches your commits from the host. Work on a branch
  and commit when a task is done: uncommitted changes never reach the
  user, and removing the sandbox discards them. Don't push unless asked.
- Before you finish a change, run the project's check from the repo
  root as a standalone command: `just check` if the justfile has that
  recipe, else `nix flake check`. A Stop hook blocks finishing until it
  has run on the final working tree (Markdown/docs-only changes
  excepted).
- Before saying a change to more than one file is done, run the
  built-in `/code-review` at `medium` on your own diff and fix what it
  confirms (docs-only and one-line changes excepted).
