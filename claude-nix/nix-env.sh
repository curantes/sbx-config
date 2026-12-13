# claude-nix mixin: single-user Nix on PATH for every shell. Sourced
# from /etc/sandbox-persistent.sh (BASH_ENV, CLAUDE_ENV_FILE) before
# env.sh. The template sets these in its image ENV; the mixin doesn't
# rely on its own ENV reaching the workload's processes.
case ":$PATH:" in
  *:/home/agent/.nix-profile/bin:*) ;;
  *) PATH=/home/agent/.nix-profile/bin${PATH:+:$PATH} ;;
esac
export PATH
export NIX_SSL_CERT_FILE="${NIX_SSL_CERT_FILE:-/etc/ssl/certs/ca-certificates.crt}"
