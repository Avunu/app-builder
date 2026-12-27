{
  description = "App Builder for Odoo: a visual builder for Odoo whose output is real source code, developed with odoo-nix (addons mode)";

  inputs = {
    # flake-parts resolves perSystem `pkgs` from an input literally named `nixpkgs`.
    nixpkgs.follows = "odoo-nix/nixpkgs";

    # OCB and every repository the addons depend on, on this branch's series
    # (.odoo-series): source trees (`flake = false`) pinned by flake.lock.
    # `nix flake update` moves them; follow it with `odoo project relock`.
    # Generated from the addons' `depends`: keep it in step with them.
    ocb = {
      url = "github:OCA/OCB/18.0";
      flake = false;
    };
    # base_tier_validation and base_tier_validation_formula, for
    # app_builder_approval and app_builder_approval_formula. They move to a
    # repository of their own for 19.0.
    oca-server-ux = {
      url = "github:OCA/server-ux/18.0";
      flake = false;
    };
    # >>> odoo-nix: inputs (managed) >>>
    odoo-nix.url = "github:Avunu/odoo-nix/release";
    standards-profile = {
      url = "github:Avunu/odoo-standards-profile/release";
      flake = false;
    };
    # <<< odoo-nix: inputs (managed) <<<
  };

  nixConfig = {
    extra-substituters = [ "https://devenv.cachix.org" ];
    extra-trusted-public-keys = [
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
    ];
  };

  # Outputs:
  #   devShells.<system>.default        devenv: PostgreSQL, Odoo, Mailpit
  #   devShells.<system>.odoo-nix-lint  the lint gate's shell
  #   packages.<system>.default         the deployed tree, the TypeScript compiled
  #   apps.<system>.relock              regenerate nix/pyproject.toml and nix/uv.lock
  outputs =
    { odoo-nix, ... }@inputs:
    let
      # A CI job gets ports of its own. Every port of the shell is a base plus
      # one offset, by default a hash of the project's name: the same for every
      # job of this repository, and the fleet's runners share hosts, so two pull
      # requests tested at once met on Odoo's HTTP port and the loser died
      # before its first test ("Port 10867 is in use by another program"). Under
      # GitHub Actions the offset is hashed from the run, its attempt, the job
      # and the runner instead. `nix develop --no-pure-eval` is what lets the
      # evaluation read them; ODOO_NIX_PORT_OFFSET, when set, still wins (newer
      # odoo-nix workflows set it themselves).
      ciRun = builtins.getEnv "GITHUB_RUN_ID";
      ciSeed = builtins.concatStringsSep "/" (
        map builtins.getEnv [
          "GITHUB_REPOSITORY"
          "GITHUB_RUN_ID"
          "GITHUB_RUN_ATTEMPT"
          "GITHUB_JOB"
          "RUNNER_NAME"
        ]
      );
    in
    odoo-nix.lib.mkFlake { inherit inputs; } (
      { ... }:
      {
        imports = [ odoo-nix.flakeModules.default ];

        systems = [
          "aarch64-darwin"
          "aarch64-linux"
          "x86_64-linux"
        ];

        perSystem =
          { lib, pkgs, ... }:
          {
            odoo-nix = {
              enable = true;
              name = "app-builder";
              workspaceRoot = ./.;
              # The one per-branch fact: the series this branch's code targets.
              odooSeries = lib.fileContents ./.odoo-series;
              addons.enable = true;
              # 0..899, as python-devops-nix's lib.ports hashes a name.
              ports.offset = lib.mkIf (ciRun != "") (
                lib.mod (lib.fromHexString (builtins.substring 0 4 (builtins.hashString "sha256" ciSeed))) 900
              );
              # NixOS's github-runner service filters out the capset syscall. Under
              # that filter Chromium's GPU process fails to launch and every tour
              # times out on Emulation.setDeviceMetricsOverride; --no-zygote avoids it.
              testBrowser = pkgs.writeShellScriptBin "chromium" ''
                exec ${lib.getExe pkgs.chromium} --no-zygote "$@"
              '';
              coreSource = inputs.ocb;
              externalSources = [
                {
                  name = "server-ux";
                  src = inputs.oca-server-ux;
                }
              ];
            };

            # The builder writes source code only where the server's operator
            # has said so, outside the database (SECURITY.md). Nothing here
            # sets that: with no explicit APP_BUILDER_ENABLE_WRITE or
            # app_builder_enable_write, writing follows odoo-bin's --dev, and
            # odoo-nix's dev server (`devenv up`) always runs with
            # --dev=<odoo-nix.devMode> ("all" by default). The test gate runs without
            # --dev and opts in itself: tests/common.py's BuilderCase and
            # BuilderHttpCase, and tests/e2e/run_probes.sh. Setting the key in
            # settings.options would make the dev shell's odoo.conf say "on"
            # for every process that reads it, --dev or not, and hide a test
            # that forgot to opt in.

            # The addons' .js is compiled, not committed, so a fresh clone and
            # `odoo-nix gate test` both need it built before Odoo serves a page:
            # without it the console's bundle is empty. odoo-nix installs on
            # entry only outside CI, hence the cleared variable; the build
            # itself takes a fraction of a second.
            #
            # CI also runs the tools/ modules under typeguard (TYPING.md, Phase 1e),
            # and fails a test that skips without being listed as expected to
            # (app_builder_base/tests/strict_skips.py): a skip there is coverage
            # that went missing, not a pass.
            devenv.shells.default.enterShell = lib.mkAfter ''
              if [ -n "''${ODOO_NIX_CI:-}" ]; then
                export APP_BUILDER_TYPEGUARD=1
                export APP_BUILDER_STRICT_SKIPS=1
              fi
              (cd "$DEVENV_ROOT" && ODOO_NIX_CI= odoo-nix-node install && odoo-nix-node build >/dev/null) \
                || echo "app-builder: compiling the TypeScript failed; the console will not load" >&2
            '';
          };
      }
    );
}
