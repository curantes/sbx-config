#!/usr/bin/env bats
# Tests for bin/sbx-claude, with a fake `sbx` on PATH that logs each
# call and answers from environment variables:
#   FAKE_LS           JSON for `sbx ls --json` (default: no sandboxes)
#   FAKE_SECRETS      output of `sbx secret ls` (default: no secrets)
#   FAKE_EXEC_STATUS  exit status of `sbx exec … claude -p` (default: 0)
#   FAKE_GATE         exit status of the gate check (default: 0, it ran)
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
		secret) [[ -z ${FAKE_SECRETS:-} ]] || echo "$FAKE_SECRETS" ;;
		exec)
			case " $* " in
			*" claude -p "*)
				timeout 2 cat >"${SBX_LOG%/*}/exec-stdin" || true
				exit "${FAKE_EXEC_STATUS:-0}"
				;;
			*" sh -c "*) exit "${FAKE_GATE:-0}" ;;
			esac
			;;
		esac
	EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/sbx"
	PATH=$BATS_TEST_TMPDIR/bin:$PATH

	# The kits a new sandbox is created from, as pinned in the script.
	workload=$(sed -n 's/^workload_pin=//p' "$script")
	kit=$(sed -n 's/^kit_pin=//p' "$script")
	[[ -n $workload && -n $kit ]]

	repo=$BATS_TEST_TMPDIR/My-Repo
	git init -q "$repo"
	repo=$(cd "$repo" && pwd -P)
	cd "$repo"
}

# calls VERB: the logged sbx calls starting with VERB; claude_call: the
# one that runs claude -p.
calls() { grep "^$1 " "$SBX_LOG" || true; }
# claude_call leaves out the random --session-id.
claude_call() {
	grep '^exec .* claude -p ' "$SBX_LOG" | sed -E 's/ --session-id [0-9a-f-]{36}//' || true
}

@test "the workload pin is the one CI tests the mixin on" {
	tested=$(sed -n 's/^ARG WORKLOAD=//p' "$BATS_TEST_DIRNAME/../../claude-nix/test/Dockerfile")
	echo "bin/sbx-claude: $workload, claude-nix/test/Dockerfile: $tested"
	[[ $workload == "$tested" ]]
}

@test "-p creates a clone-mode sandbox, then runs claude -p in it" {
	run "$script" -p 'fix the tests'
	[[ $status -eq 0 ]]
	[[ $(calls create) == "create --name claude-my-repo --kit $kit --clone $workload $repo" ]]
	[[ $(claude_call) == "exec -i -w $repo claude-my-repo claude -p --permission-mode bypassPermissions -- fix the tests" ]]
	[[ -z $(calls run) ]]
	[[ $output == *"git fetch --no-tags sandbox-claude-my-repo"* ]]
	[[ $output == *"has no Claude login"* ]]
}

@test "a global anthropic secret leaves out the hints about logging in" {
	FAKE_SECRETS=anthropic run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ $(calls secret) == "secret ls --global --service anthropic -q" ]]
	[[ -n $(calls create) ]]
	[[ $output != *login* ]]

	FAKE_SECRETS=anthropic run "$script"
	[[ $status -eq 0 ]]
	[[ -n $(calls run) ]]
	[[ $output != *login* ]]
}

@test "without that secret a new sandbox gets the hint about /login" {
	run "$script"
	[[ $status -eq 0 ]]
	[[ $output == *"for /login, run 'sbx settings set browser.enabled true'"* ]]
}

@test "-p reuses the sandbox that has this workspace, whatever its name" {
	FAKE_LS="[{\"name\": \"other\", \"workspaces\": [\"$repo\"]}]" run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ -z $(calls create) ]]
	[[ $(claude_call) == "exec -i -w $repo other claude -p --permission-mode bypassPermissions -- hi" ]]
	[[ $output != *"has no Claude login"* ]]
	[[ $output == *"git fetch --no-tags sandbox-other; or, if it was created with --direct, check .git/config"* ]]
}

@test "-p --direct says to check .git/config, not to fetch" {
	run "$script" --direct -p hi
	[[ $status -eq 0 ]]
	[[ $(calls create) == "create --name claude-my-repo --kit $kit $workload $repo" ]]
	[[ $output == *"check .git/config and .git/hooks before running Git"* ]]
	[[ $output != *"git fetch"* ]]
}

@test "-p passes a prompt that starts with a dash as the prompt" {
	run "$script" -p '--help me'
	[[ $status -eq 0 ]]
	[[ $(claude_call) == *" -- --help me" ]]
}

@test "-p on an existing sandbox says creation options are ignored" {
	FAKE_LS="[{\"name\": \"other\", \"workspaces\": [\"$repo\"]}]" run "$script" -p hi -- --cpus 8
	[[ $status -eq 0 ]]
	[[ $output == *"ignored"* ]]
	[[ $(claude_call) != *cpus* ]]
}

@test "-p - reads the prompt from stdin" {
	run bash -c "printf 'line one\nline two' | '$script' -p -"
	[[ $status -eq 0 ]]
	[[ $(claude_call | head -1) == "exec -i -w $repo claude-my-repo claude -p --permission-mode bypassPermissions -- line one" ]]
	grep -qx 'line two' "$SBX_LOG"
}

@test "-p gives claude an empty stdin" {
	run bash -c "yes | '$script' -p hi"
	[[ $status -eq 0 ]]
	[[ $(<"$BATS_TEST_TMPDIR/exec-stdin") == "" ]]
}

@test "-p checks the gate for its own session" {
	run "$script" -p hi
	[[ $status -eq 0 ]]
	id=$(grep -oE -- '--session-id [0-9a-f-]{36} ' "$SBX_LOG" | cut -d' ' -f2)
	[[ $id =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
	# The script spans lines; the session id is its last argument.
	grep -q "^exec -w $repo claude-my-repo sh -c" "$SBX_LOG"
	grep -q " sh $id\$" "$SBX_LOG"
}

@test "-p fails when the sandbox's check gate didn't run" {
	FAKE_GATE=1 run "$script" -p hi
	[[ $status -eq 1 ]]
	[[ $output == *"check gate didn't run"* ]]
}

@test "-p fails when it can't tell whether the gate ran" {
	FAKE_GATE=125 run "$script" -p hi
	[[ $status -eq 1 ]]
	[[ $output == *"couldn't check whether the check gate ran"*"exited 125"* ]]
}

@test "-p doesn't expect the gate where it has nothing to watch" {
	FAKE_GATE=3 run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ $output != *"check gate"* ]]
}

@test "-p keeps Claude's failure when the gate didn't run either" {
	FAKE_GATE=1 FAKE_EXEC_STATUS=3 run "$script" -p hi
	[[ $status -eq 3 ]]
}

@test "-p warns, but doesn't fail, when the sandbox has no gate" {
	FAKE_GATE=2 run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ $output == *"has no check gate"* ]]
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
	[[ $(calls create) == *" --clone --cpus 4 $workload $repo" ]]
}

@test "-p --dry-run only prints what it would run" {
	run "$script" --dry-run -p hi
	[[ $status -eq 0 ]]
	[[ $output == *"would run: sbx create --name claude-my-repo"* ]]
	[[ $output == *"would run: sbx exec -i -w $repo claude-my-repo claude -p --session-id "*" --permission-mode bypassPermissions -- hi"* ]]
	[[ -z $(calls create) && -z $(calls exec) ]]
}

@test "without -p a new sandbox is created and attached with sbx run" {
	run "$script"
	[[ $status -eq 0 ]]
	[[ $(calls run) == "run --name claude-my-repo --kit $kit --clone $workload $repo" ]]
	[[ -z $(calls create) && -z $(calls exec) ]]
}

@test "the pins are kit references by tag and digest" {
	[[ $workload =~ ^docker\.io/sbx/claude:[^@]+@sha256:[0-9a-f]{64}$ ]]
	[[ $kit =~ ^ghcr\.io/curantes/claude-nix:main@sha256:[0-9a-f]{64}$ ]]
}

@test "SBX_CLAUDE_KIT creates the sandbox with that kit directory, as an absolute path" {
	mkdir "$BATS_TEST_TMPDIR/kit"
	SBX_CLAUDE_KIT=../kit run "$script"
	[[ $status -eq 0 ]]
	dir=$(cd "$BATS_TEST_TMPDIR/kit" && pwd -P)
	[[ $(calls run) == "run --name claude-my-repo --kit $dir --clone $workload $repo" ]]
}

@test "SBX_CLAUDE_WORKLOAD takes a kit directory too, as an absolute path" {
	mkdir "$BATS_TEST_TMPDIR/workload"
	SBX_CLAUDE_WORKLOAD=../workload run "$script"
	[[ $status -eq 0 ]]
	dir=$(cd "$BATS_TEST_TMPDIR/workload" && pwd -P)
	[[ $(calls run) == "run --name claude-my-repo --kit $kit --clone $dir $repo" ]]
}

@test "SBX_CLAUDE_KIT and SBX_CLAUDE_WORKLOAD pass kit references through" {
	SBX_CLAUDE_KIT=ghcr.io/example/kit:1.0.0 SBX_CLAUDE_WORKLOAD=claude run "$script" -p hi
	[[ $status -eq 0 ]]
	[[ $(calls create) == "create --name claude-my-repo --kit ghcr.io/example/kit:1.0.0 --clone claude $repo" ]]
}

@test "directories in the repository named like the pins don't replace them" {
	mkdir -p "$kit" "$workload"
	run "$script"
	[[ $status -eq 0 ]]
	[[ $(calls run) == "run --name claude-my-repo --kit $kit --clone $workload $repo" ]]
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
