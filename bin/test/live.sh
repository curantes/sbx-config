#!/usr/bin/env bash
# Live test of the hardened baseline and sbx-claude on real sbx, in a
# throwaway repository and sandbox, both removed at the end. Changes no
# sbx settings.
#
#   bin/test/live.sh [SBX_CLAUDE] [-- APPLY_ARGS...]
#
# Tests this checkout's sbx-claude, or the one given, e.g. the installed
# one: bin/test/live.sh "$(command -v sbx-claude)". APPLY_ARGS are the
# arguments you use policy/apply.sh with, e.g. --browser. Sends Claude one
# short prompt. Needs a login to sbx and /dev/kvm, so CI can't run it.
# Exits 1 if a check fails, 2 if it can't start.
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd -P)
case ${1-} in
  -h|--help) sed -n '2,/^set /{/^set /d;s/^# \{0,1\}//p;}' "$0"; exit 0 ;;
esac
sbx_claude=$root/bin/sbx-claude
if (( $# )) && [[ $1 != -- ]]; then sbx_claude=$1; shift; fi
if (( $# )); then
  [[ $1 == -- ]] || { echo "unknown argument: $1" >&2; exit 2; }
  shift
fi
apply_args=("$@")

fails=0
ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; fails=$((fails + 1)); }
skip() { echo "SKIP  $*"; }
indent() { sed 's/^/   | /'; }

for cmd in sbx jq git curl "$sbx_claude"; do
  command -v "$cmd" >/dev/null || { echo "live.sh needs $cmd" >&2; exit 2; }
done
sbx ls -q >/dev/null || { echo "sbx doesn't answer (logged in? keyring unlocked?)" >&2; exit 2; }

# In the home directory: that is where the repositories are.
work=$(mktemp -d "$HOME/sbx-live-test-XXXXXX") || exit 2
repo=$work/$(basename "$work" | tr '[:upper:]' '[:lower:]')
name=claude-$(basename "$repo")
server='' smoke='' created=0
# Not a pipeline: grep -q could end sbx early, which pipefail reports.
exists() { local names; names=$(sbx ls -q) && grep -qxF "$name" <<<"$names"; }
cleanup() {
  [[ -n $server ]] && kill "$server" 2>/dev/null
  [[ -n $smoke ]] && kill "$smoke" 2>/dev/null
  if (( created )); then
    sbx rm --force "$name" || echo "couldn't remove the sandbox $name: see sbx ls" >&2
  fi
  rm -rf -- "$work"
}
trap cleanup EXIT

mkdir "$repo" "$work/empty"
echo canary > "$work/canary"
git -C "$repo" init -qb main
echo hello > "$repo/README.md"
git -C "$repo" add README.md
git -C "$repo" -c user.name=live -c user.email=live@example.invalid \
  -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm init || exit 2

guest() { timeout 120 sbx --no-input exec -w "$repo" "$name" bash -c "$1" </dev/null; }
# guest_says DESCRIPTION SCRIPT WANTED: compares the last line printed. An
# exec that itself fails prints something else, so it never passes.
guest_says() {
  local got
  got=$(guest "$2" 2>&1 | tail -n 1)
  if [[ $got == "$3" ]]; then ok "$1"; else bad "$1 (wanted '$3', got '$got')"; fi
}

echo "== settings"
if out=$("$root/policy/apply.sh" --dry-run "${apply_args[@]}" 2>&1); then
  # Other notes are only for you to judge.
  grep '^note' <<<"$out" | indent
  if grep -E "^(change|warn)|^note .*'balanced'" <<<"$out"; then
    bad "differs from the baseline (above)"
  else
    ok "matches the baseline"
  fi
else
  indent <<<"$out"
  bad "apply.sh --dry-run failed"
fi

echo "== sbx-claude"
if "$sbx_claude" --dry-run "$work/empty" >/dev/null 2>&1; then
  bad "accepts a folder that isn't a repository"
else
  ok "refuses a folder that isn't a repository"
fi
echo "creating the sandbox, with one headless prompt (slow with a new kit)"
created=1
out=$("$sbx_claude" -p 'Reply with exactly: pong' "$repo" 2>&1)
status=$?
indent <<<"$out"
exists || { bad "the sandbox wasn't created"; exit 1; }
ok "created $name"
# Without the wrapper's own messages.
said=$(grep -v '^sbx-claude: ' <<<"$out")
if grep -q 'has no check gate' <<<"$out"; then
  bad "the sandbox has no check gate"
elif ((status == 0)) && grep -qi pong <<<"$said"; then
  ok "headless Claude answers, with the check gate loaded"
elif [[ -z $(sbx secret ls --global --service anthropic -q) ]]; then
  skip "headless Claude: new sandboxes have no login (no 'anthropic' sbx secret)"
else
  bad "headless Claude, or its check gate, failed (status $status, output above)"
fi
if "$sbx_claude" --dry-run "$repo" 2>&1 | grep -xF "would run: sbx run --name $name" >/dev/null; then
  ok "a second call resumes it"
else
  bad "a second call doesn't resume it"
fi

# The slowest check, in folders of its own: runs next to the others.
timeout 900 sbx exec -i "$name" env BASH_ENV=/etc/sandbox-persistent.sh \
  bash -s < "$root/claude-nix/test/smoke.sh" > "$work/smoke.log" 2>&1 &
smoke=$!

echo "== isolation"
guest_says "commands run in the sandbox" 'echo alive' alive
kernel=$(guest 'uname -r' 2>/dev/null | tail -n 1)
if [[ -n $kernel && $kernel != "$(uname -r)" ]]; then
  ok "own kernel ($kernel)"
else
  bad "kernel: '$kernel', the host has $(uname -r)"
fi
guest_says "a host file next to the repository is out of reach" \
  "[ -e '$work/canary' ] && echo visible || echo hidden" hidden
guest_says "the host's ~/.ssh is out of reach" \
  "[ -e '$HOME/.ssh' ] && echo visible || echo hidden" hidden
# 0: it has keys; 1: it answers, without keys for now; 2: no agent.
guest_says "no SSH agent" 'ssh-add -l >/dev/null 2>&1; echo "status $?"' 'status 2'
guest_says "no GitHub login" \
  'curl -s -m 20 -o /dev/null -w "%{http_code}\n" https://api.github.com/user' 401

echo "== clone mode"
guest_says "Claude can write in its clone" \
  'echo x > planted.txt && printf "#!/bin/sh\n" > .git/hooks/pre-commit && echo written' written
if [[ -e $repo/planted.txt || -e $repo/.git/hooks/pre-commit ]]; then
  bad "that reached the host checkout"
else
  ok "none of it reached the host checkout"
fi
guest_says "the host repository is read-only there, for root too" \
  '[ -d /run/sandbox/source ] || { echo no-source; exit; }; sudo -n true || { echo no-sudo; exit; }; sudo -n touch /run/sandbox/source/x 2>/dev/null && echo writable || echo read-only' read-only
guest_says "it can commit" \
  'git switch -qc live-test && git add planted.txt && git -c user.name=live -c user.email=live@example.invalid -c commit.gpgsign=false commit -qm planted && echo committed' committed
if git -C "$repo" fetch -q --no-tags --no-recurse-submodules "sandbox-$name" &&
  git -C "$repo" cat-file -e "refs/remotes/sandbox-$name/live-test:planted.txt"; then
  ok "the host can fetch that commit"
else
  bad "the host can't fetch that commit"
fi

echo "== network"
guest_says "an allowed host works (cache.nixos.org)" \
  'curl -sf -m 20 -o /dev/null https://cache.nixos.org/nix-cache-info && echo open || echo blocked' open
guest_says "another host is blocked (example.com)" \
  'curl -sf -m 20 -o /dev/null https://example.com && echo open || echo blocked' blocked
guest_says "going around the proxy is blocked (1.1.1.1)" \
  'curl -sk --noproxy "*" -m 10 -o /dev/null https://1.1.1.1 && echo open || echo blocked' blocked
if command -v python3 >/dev/null; then
  port=$((20000 + RANDOM % 20000))
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$work/empty" >/dev/null 2>&1 &
  server=$!
  sleep 1
  if curl -sf --noproxy '*' -o /dev/null "http://127.0.0.1:$port/"; then
    # Through the proxy, and around it.
    guest_says "a service on the host's localhost is out of reach" \
      "for h in host.docker.internal gateway.docker.internal 127.0.0.1; do for direct in '' '*'; do curl -sf --noproxy \"\$direct\" -m 5 -o /dev/null http://\$h:$port/ && { echo open; exit; }; done; done; echo blocked" blocked
  else
    skip "host localhost: the test server didn't start"
  fi
else
  skip "host localhost: no python3"
fi

echo "== kit"
if wait "$smoke" && grep -q '^smoke test passed' "$work/smoke.log"; then
  ok "smoke test: Nix, dev shell, check gate, skill packs"
else
  tail -n 15 "$work/smoke.log" | indent
  bad "smoke test"
fi
smoke=''

echo "== $fails failed"
((fails == 0))
