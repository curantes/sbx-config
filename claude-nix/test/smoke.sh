#!/usr/bin/env bash
# Smoke test for the claude-nix mixin. CI runs it as agent in the mixin
# laid over the pinned workload (test/Dockerfile, after the install
# hook); in a sandbox, run it with:
#   sbx exec -i NAME env BASH_ENV=/etc/sandbox-persistent.sh \
#     bash -s < claude-nix/test/smoke.sh
set -euo pipefail

grep -q "claude-nix" /etc/claude-code/CLAUDE.md
grep -q '/code-review' /etc/claude-code/CLAUDE.md

# The check gate: every managed hook runs it, and it exists.
settings=/etc/claude-code/managed-settings.json
gate=$(python3 - "$settings" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1]))["hooks"]
events = {"SessionStart", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Stop"}
assert set(hooks) == events, sorted(hooks)
commands = {h["command"] for groups in hooks.values() for g in groups for h in g["hooks"]}
assert len(commands) == 1 and next(iter(commands)).endswith("/claude-check-gate"), commands
print(commands.pop())
PY
)
test -x "${gate##* }"
just --version

# ... and it blocks finishing with an unchecked change. It runs in its
# own repository, before the dev shell below exists.
(
  repo=$(mktemp -d) state=$(mktemp -d)
  cd "$repo"
  git init -q
  echo '{ outputs = _: { }; }' > flake.nix
  git add flake.nix
  git -c user.name=smoke -c user.email=smoke@example.invalid commit -qm init
  # As Claude Code runs it: the command line from the settings, in sh.
  hook() {
    printf '{"hook_event_name":"%s","session_id":"smoke","cwd":"%s"%s}' "$1" "$repo" "${2:-}" |
      CLAUDE_PROJECT_DIR=$repo XDG_STATE_HOME=$state sh -c "$gate"
  }
  hook SessionStart ',"source":"startup"' >/dev/null
  test -z "$(hook Stop ',"stop_hook_active":false')"
  echo '# changed' >> flake.nix
  hook Stop ',"stop_hook_active":false' | tee "$state/stop.json"
  grep -q '"decision": *"block"' "$state/stop.json"
)

# Skill packs: whole-folder links into the store, plugins with no hooks,
# MCP or LSP servers. Only the links are ours: in a logged-in sandbox
# Claude Code adds its own folders there (synced).
packs=0
for pack in "$HOME"/.claude/skills/*; do
  [[ -L $pack ]] || continue
  real=$(readlink -f "$pack")
  [[ $real == /nix/store/* && ${real##*/} == "${pack##*/}" ]]
  test -f "$real/.claude-plugin/plugin.json"
  if find "$real" \( -name hooks -o -name hooks.json -o -name .mcp.json -o -name .lsp.json \) | grep -q .; then
    echo "skill pack $pack ships hooks or servers" >&2
    exit 1
  fi
  packs=$((packs + 1))
done
(( packs >= 2 ))
echo "check gate and $packs skill packs installed"

cd "$(mktemp -d)"
echo "use flake" > .envrc
cat > flake.nix <<'NIX'
{
  inputs.nixpkgs.url = "nixpkgs";
  outputs = { nixpkgs, ... }:
    let pkgs = nixpkgs.legacyPackages.x86_64-linux; in {
      devShells.x86_64-linux.default = pkgs.mkShell { packages = [ pkgs.hello ]; };
    };
}
NIX

# A non-interactive bash gets the dev shell through BASH_ENV.
bash -c 'hello --version' | head -1

# A broken flake must warn, not fail silently. Sleep so the edit is
# newer than the nix-direnv cache.
sleep 1
sed -i 's/pkgs.hello/pkgs.doesNotExist/' flake.nix
bash -c true 2>&1 | tee err.txt | tail -n 3
grep -q '^claude-nix: loading the dev shell' err.txt
grep -q 'doesNotExist' err.txt
echo "smoke test passed"
