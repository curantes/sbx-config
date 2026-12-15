#!/usr/bin/env bash
# Apply the hardened sbx baseline: settings, and a check of the global
# network policy. Idempotent: only changes what differs, and prints it.
#
#   policy/apply.sh [--dry-run] [--browser] [--allow-local-kits]
#
# Kits bring the hosts they need, for their own sandboxes only. Switching
# the global policy from `balanced` to `deny-all` is a separate, manual
# step because it needs `sbx policy reset`; see policy/README.md.
set -euo pipefail
self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
cd "$(dirname "$self")"
command -v jq >/dev/null || { echo "apply.sh needs jq" >&2; exit 2; }

dry=0 browser=false local_kits=false
for arg in "$@"; do
  case $arg in
    --dry-run) dry=1 ;;
    --browser) browser=true ;;
    --allow-local-kits) local_kits=true ;;
    -h|--help) sed -n '2,10s/^# \{0,1\}//p' "$self"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

restart=0 changed_settings=0
run() {
  local out
  if (( dry )); then echo "  would run: $*"; return; fi
  out=$("$@" 2>&1) || { echo "$out" >&2; return 1; }
  echo "  ran: $*"
  [[ $out == *"daemon restart"* ]] && restart=1
  return 0
}

setting() {
  local key=$1 want=$2 cur
  cur=$(sbx settings get "$key")
  if [[ $cur == "$want" ]]; then
    echo "ok      $key = $want"
  else
    echo "change  $key: ${cur:-<unset>} -> $want"
    run sbx settings set "$key" "$want"
    (( dry )) || changed_settings=1
  fi
}

# Like setting, for a JSON value: compares independent of formatting.
json_setting() {
  local key=$1 want=$2 cur
  cur=$(sbx settings get "$key")
  if [[ $(jq -cS . <<<"$cur" 2>/dev/null) == "$(jq -cS . <<<"$want")" ]]; then
    echo "ok      $key = $want"
  else
    echo "change  $key: ${cur:-<unset>} -> $want"
    run sbx settings set "$key" "$want"
    (( dry )) || changed_settings=1
  fi
}

echo "== settings"
# Sandboxes must not sign with the host's SSH keys (or hold GitHub
# credentials, see below): fetch their commits and push from the host.
setting ssh.agentForwardingEnabled false
# Don't mount the host's shared agent skills store into sandboxes.
setting skills.defaultMode off
# Kits run their install steps as root, and since v0.54 the agents
# themselves are kits (docker.io/sbx/claude, ...). sbx can't verify the
# legacy cosign signatures Docker puts on them, so requiring a signature
# blocks every agent. Instead, only accept remote kits from Docker's own
# namespaces (default: all of docker.io and dhi.io), plus the claude-nix
# mixin this repository publishes. See policy/README.md.
setting kit.requireSignature false
json_setting kit.allowedSources '["docker.io/sbx/","dhi.io/","ghcr.io/curantes/claude-nix"]'
setting kit.allowLocalKits "$local_kits"
# Keep host clipboard and Claude remote control out of reach, and never
# upload diagnostics bundles automatically.
setting clipboard.imagePaste false
setting claude.remoteControl false
setting diagnostics.autoUpload no
# Sandboxed code must not open URLs in the host browser, where you are
# logged in. Turn it on only while running `/login` (Pro/Max) in a new
# sandbox (see policy/README.md), or keep it on with --browser.
setting browser.enabled "$browser"

echo "== secrets"
# No GitHub credentials in any sandbox: an agent that can push or open
# pull requests as you can also reach every repository the token can.
# Only reported: remove them yourself with `sbx secret rm`.
if github=$(sbx secret ls --service github -q 2>&1); then
  if [[ -n $github ]]; then
    echo "warn    GitHub secrets stored; sandboxes using them can push as you:"
    while read -r secret; do echo "          $secret"; done <<<"$github"
  else
    echo "ok      no GitHub secrets"
  fi
else
  echo "note    couldn't list secrets: $github"
fi

echo "== network policy"
if [[ -z $(sbx policy ls --source local -q 2>/dev/null) ]]; then
  echo "The global network policy isn't initialized. Run one of:" >&2
  echo "  sbx policy init deny-all   # recommended, see policy/README.md" >&2
  echo "  sbx policy init balanced" >&2
  exit 1
fi
# `balanced` adds default network allow rules; `deny-all` adds only
# filesystem defaults.
if [[ -n $(sbx policy ls --source local --created-via default --type network -q 2>/dev/null) ]]; then
  echo "note    global policy is 'balanced' (broad default allow rules);"
  echo "        see policy/README.md to switch to deny-all"
else
  echo "ok      global policy has no default allow rules (deny-all)"
fi

# The claude-nix template needed these hosts in the global policy; its
# kit allows them per sandbox. Only reported: you may want them anyway.
old=()
for host in cache.nixos.org tarballs.nixos.org github.com api.github.com \
  codeload.github.com objects.githubusercontent.com; do
  if sbx policy check network "$host:443" --json | grep -q '"allowed": *true'; then
    old+=("$host:443")
  fi
done
if (( ${#old[@]} )); then
  echo "note    the global policy allows hosts only the claude-nix template needed"
  echo "        (its kit allows them per sandbox); to remove rules you added for it:"
  echo "          sbx policy rm network --resource $(IFS=,; echo "${old[*]}")"
fi

if (( dry )); then
  echo "(dry run: nothing changed)"
elif (( changed_settings )); then
  # Network rules apply to new connections right away; settings don't.
  echo "== next steps"
  (( restart )) && echo "- Restart the daemon so all settings take effect: sbx daemon restart"
  echo "- Recreate existing sandboxes (sbx rm <name>); settings apply to new ones."
fi
exit 0
