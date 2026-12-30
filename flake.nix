{
  description = "sbx-config: dev shell and checks";

  # The branch the kit's nixpkgs follows too (claude-nix.dockerfile);
  # Renovate bumps both.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # What the lint check runs, in the dev shell too.
      linters = pkgs: [
        pkgs.actionlint
        pkgs.renovate
        pkgs.shellcheck
        pkgs.zizmor
      ];
    in
    {
      # The tools the scripts and workflows use. sbx and docker come from
      # the host. No shellHook: direnv would run it on the host.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = linters pkgs ++ [
            pkgs.bats
            pkgs.jq
            pkgs.skopeo
            pkgs.yq-go
          ];
        };
      });

      # Everything that needs no docker. The kit build and its smoke test
      # only run in CI (.github/workflows/build.yml).
      checks = forAllSystems (pkgs: {
        lint =
          pkgs.runCommand "lint"
            {
              nativeBuildInputs = linters pkgs;
            }
            ''
              cd ${self}
              shellcheck -s bash bin/sbx-claude bin/test/*.sh policy/apply.sh claude-nix/*.sh claude-nix/test/*.sh
              actionlint .github/workflows/*.yml
              # Leaves out the audits that ask GitHub: no network. Strict, or
              # it skips a workflow it can't parse and still passes.
              zizmor --offline --no-progress --strict-collection .github/workflows
              # Doesn't check that the presets in `extends` exist: no network.
              HOME=$TMPDIR renovate-config-validator --strict --no-global .github/renovate.json5
              touch $out
            '';

        sbx-claude =
          pkgs.runCommand "sbx-claude-tests"
            {
              nativeBuildInputs = [
                pkgs.bats
                pkgs.git
                pkgs.jq
              ];
            }
            ''
              cp -r ${self}/bin bin
              chmod -R u+w bin
              # Its workload pin must match the script's.
              install -D ${self}/claude-nix/test/Dockerfile claude-nix/test/Dockerfile
              # The build sandbox has no /usr/bin/env, which the script and
              # the test's fake sbx start with.
              substituteInPlace bin/sbx-claude bin/test/*.bats \
                --replace-quiet '#!/usr/bin/env bash' '#!${pkgs.runtimeShell}'
              export HOME=$TMPDIR
              bats bin/test
              touch $out
            '';
      });
    };
}
