#!/usr/bin/env bats
# Tests for bin/sbx-claude, with a fake `sbx` on PATH that logs each
# call and answers from environment variables:
#   FAKE_LS           JSON for `sbx ls --json` (default: no sandboxes)
#   FAKE_EXEC_STATUS  exit status of `sbx exec` (default: 0)
# Run with: bats bin/test

setup() {
	script=$BATS_TEST_DIRNAME/../sbx-claude
	export SBX_LOG=$BATS_TEST_TMPDIR/sbx.log
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	cat >"$BATS_TEST_TMPDIR/bin/sbx" <<-'EOF'
		#!/usr/bin/env bash
		printf '%s\n' "$*" >>"$SBX_LOG"
		case $1 in
		ls) echo "${FAKE_LS:-[]}" ;;
		settings) echo false ;;
		exec)
			timeout 2 cat >"${SBX_LOG%/*}/exec-stdin" || true
			exit "${FAKE_EXEC_STATUS:-0}"
			;;
		esac
	EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/sbx"
	PATH=$BATS_TEST_TMPDIR/bin:$PATH

	repo=$BATS_TEST_TMPDIR/My-Repo
	git init -q "$repo"
	repo=$(cd "$repo" && pwd -P)
	cd "$repo"
}

# calls VERB: the logged sbx calls starting with VERB.
calls() { grep "^$1 " "$SBX_LOG" || true; }

@test "-p creates a clone-mode sandbox, then runs claude -p in it" {
	run "$script" -p 'fix the tests'
	[[ $status -eq 0 ]]
	[[ $(calls create) == "create --name claude-my-repo --pull never --template localhost/claude-nix:latest --clone claude $repo" ]]
	[[ $(calls exec) == "exec -i -w $repo claude-my-repo claude -p --permission-mode bypassPermissions -- fix the tests" ]]
	[[ -z $(calls run) ]]
	[[ $output == *"git fetch sandbox-claude-my-repo"* ]]
	[[ $output == *"has no Claude login"* ]]
}

@test "-p reuses the sandbox that has this workspace, whatever its name" {
	FAKE_LS="[{\"name\": \"other\", \"workspaces\": [\"$repo\"]}]" run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ -z $(calls create) ]]
	[[ $(calls exec) == "exec -i -w $repo other claude -p --permission-mode bypassPermissions -- hi" ]]
	[[ $output != *"has no Claude login"* ]]
}

@test "-p passes a prompt that starts with a dash as the prompt" {
	run "$script" -p '--help me'
	[[ $status -eq 0 ]]
	[[ $(calls exec) == *" -- --help me" ]]
}

@test "-p on an existing sandbox says creation options are ignored" {
	FAKE_LS="[{\"name\": \"other\", \"workspaces\": [\"$repo\"]}]" run "$script" -p hi -- --cpus 8
	[[ $status -eq 0 ]]
	[[ $output == *"ignored"* ]]
	[[ $(calls exec) != *cpus* ]]
}

@test "-p - reads the prompt from stdin" {
	run bash -c "printf 'line one\nline two' | '$script' -p -"
	[[ $status -eq 0 ]]
	grep -qxF 'exec -i -w '"$repo"' claude-my-repo claude -p --permission-mode bypassPermissions -- line one' "$SBX_LOG"
	grep -qx 'line two' "$SBX_LOG"
}

@test "-p gives claude an empty stdin" {
	run bash -c "yes | '$script' -p hi"
	[[ $status -eq 0 ]]
	[[ $(<"$BATS_TEST_TMPDIR/exec-stdin") == "" ]]
}

@test "-p returns Claude's exit status" {
	FAKE_EXEC_STATUS=3 run "$script" -p hi
	[[ $status -eq 3 ]]
	[[ $output == *"exited with status 3"* ]]
}

@test "-p without a prompt, or with an empty one, is refused" {
	run "$script" -p
	[[ $status -eq 2 ]]
	run "$script" -p ''
	[[ $status -eq 1 ]]
	[[ ! -e $SBX_LOG ]]
}

@test "-p passes arguments after -- to sbx create" {
	run "$script" -p hi -- --cpus 4
	[[ $status -eq 0 ]]
	[[ $(calls create) == *" --clone --cpus 4 claude $repo" ]]
}

@test "-p --dry-run only prints what it would run" {
	run "$script" --dry-run -p hi
	[[ $status -eq 0 ]]
	[[ $output == *"would run: sbx create --name claude-my-repo"* ]]
	[[ $output == *"would run: sbx exec -i -w $repo claude-my-repo claude -p --permission-mode bypassPermissions -- hi"* ]]
	[[ -z $(calls create) && -z $(calls exec) ]]
}

@test "without -p a new sandbox is created and attached with sbx run" {
	run "$script"
	[[ $status -eq 0 ]]
	[[ $(calls run) == "run --name claude-my-repo --pull never --template localhost/claude-nix:latest --clone claude $repo" ]]
	[[ -z $(calls create) && -z $(calls exec) ]]
}

@test "without -p an existing sandbox is resumed" {
	FAKE_LS="[{\"name\": \"other\", \"workspaces\": [\"$repo\"]}]" run "$script"
	[[ $status -eq 0 ]]
	[[ $(calls run) == "run --name other" ]]
}

@test "outside a Git repository clone mode is refused" {
	cd "$BATS_TEST_TMPDIR/bin"
	run "$script" -p hi
	[[ $status -eq 1 ]]
	[[ $output == *"not in a Git repository"* ]]
}
