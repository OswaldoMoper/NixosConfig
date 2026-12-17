# Architecture Overview

This repository is a **library of NixOS modules**. That is the fact that explains most of the rest: `spartanWSL` is the only host it configures directly, while the modules, `lib/` and `scripts/` are the product.

Currently optimized for `x86_64-linux`.

- **Multihost**: each file in `hosts/` becomes a NixOS configuration
- **Multiuser**: declarative users with Home Manager integration
- **Multiapp**: web applications defined through the `webStack` module
- **Modular**: reusable NixOS modules in `nixosModules/`
- **Single flake**: all systems share the same base

## Two sweeps, and only one of them is automatic

**Hosts are auto-detected.** The flake reads every `.nix` file in `hosts/` and generates `nixosConfigurations.<host>`, plus `deploy.nodes` where a `deployment` is declared. Adding a machine needs zero changes to `flake.nix`.

**Modules are swept once.** The `nixosModules` *output* is a directory sweep, so a new file there is exported to consumers automatically. This repo's own hosts are built from the same sweep, so a module that is shipped is also evaluated here. Each is exported as its path, so a module that arrives twice — listed by a consumer and imported by another module — is recognised and declared once.

Both sweeps are one function — `lib.nixFilesIn`, exported like the rest of `lib/` — so the `.nix` filter cannot be present in one and missing in the other. It has to be there: anything else in that directory would be exported as a module and break **the consuming flake**, not this one. That is not hypothetical — the module sweep once lacked the filter, and the failure showed up downstream.

## Deployment architecture

`deployment.nix` defines a declarative DSL for deploy-rs — hostname, `fastConnection`, profiles, activation paths, and the two rollback switches — which `lib.mkDeployNodes` flattens into `deploy.nodes`.

`lib.mkPreDeployApps` generates the gated alternative per node: `deploy-<node>` plus the guards individually. See [the gate and its guards](./scripts/guards.md).

`lib.mkVmApps` generates `run-<host>-vm` for every host that can boot one, so a change can be seen working locally before it reaches a machine. It is the **same** configuration — `vm.nix` fills in NixOS's `vmVariant`, so the host closure does not move. See [local VMs](./modules/vm.md).

`lib.mkLocalRunApps` generates `run-<host>-local`: the same host's app units as plain processes against a throwaway postgres. **Weaker than the VM on purpose** — no activation, no systemd, no nginx — and correspondingly faster. It answers "does the app work", where the VM answers "does the configuration work". See [run-local](./scripts/run-local.md).

Deploys **build where you run them** and only copy the closure, so the servers never compile the apps. That is why binary caches are declared on the host that builds rather than in `common.nix`.

## What `nix flake check` here does and does not see

What each check sees:

| | |
| --- | --- |
| `checks.hosts` | forces `system.build.toplevel.drvPath` for **every** host in `hosts/`. That is an *evaluation*, not a build: assertions fire, option types are enforced, and a module that no longer evaluates fails here rather than in the consuming flake after a push |
| `checks.fixture` | forces the same `drvPath` for `tests/fixture/host.nix`, a host outside `hosts/` built from the same module list plus the cattleServer stand-in: `webStack` behind nginx with a managed app that has a database, `default`, `rateLimit` and `behindCloudflare`; `postgresql` with `ensure` and `authRules`; `watcher`, `alerts` and `sentinel`; and a full `deployment`, with stub packages. Evaluation only, like `hosts`, and no deploy node |
| `checks.fixture-apps` | builds what `mkPreDeployApps`, `mkVmApps`, `mkLocalRunApps` and `mkDeployNodes` give the fixture host alone: its pre-deploy apps, with a stub `deploy` as `deployPkg` so the deploy gate's wrapper is built too, its VM runner (and so the VM itself), its local run and the paths of its deploy node's profiles, all in one `linkFarm`. A build, not only an evaluation |
| `checks.scripts` | shellcheck over all of `scripts/` |
| `checks.deploy-gate` | runs `scripts/deploy-gate.sh` through `tests/deploy-gate.sh`, against fake ssh, nix, deploy, guards, census and backup: where each case stops and what it ran |
| `checks.postgresql-rename` | runs `scripts/postgresql-rename.sh` through `tests/postgresql-rename.sh`, against a fake `runuser` and `psql`: what each of the four states of a database rename sends and leaves, that a server that does not answer exits 1, and that a rename that keeps failing reopens the old database |
| `checks.pins-guard` | runs `scripts/pins-guard.sh` through `tests/pins-guard.sh`, against a fake `ssh` that answers the revision the box runs and a git repository holding that revision's `flake.lock` and the one about to deploy: that a lock where nothing moved passes, that any other moved input passes and is reported, that a moved application input stops with exit 1 when `GATE_PIN_OK` does not name it, and that a box that does not answer exits 2 |
| `checks.access-guard` | runs `scripts/access-guard.sh` through `tests/access-guard.sh`, against a fake `ssh` that reaches a host's `/etc` built in the test and a fake `sh` that reads it as `/etc` on the box itself: that no closure argument exits 2, that a closure with no authorized keys exits 1, that a host refusing the key exits 2, that an unreachable host is skipped with exit 0, that a host listing no keys exits 2, that a closure keeping every live key passes, that a live key the closure lacks is reported and still exits 0, that `.mode` siblings and comment lines are not keys, that `ACCESS_SSH_CONFIG` reaches ssh as `-F`, and that `ACCESS_LOCAL=1` compares without ssh |
| `checks.freshness-guard` | runs `scripts/freshness-guard.sh` through `tests/freshness-guard.sh`, against a checkout of a bare repository built in the test: that a directory that is not a git checkout and a branch with no upstream pass with a warning, that a remote that cannot be fetched exits 2, that a checkout behind its remote passes and names the missing commits, that one ahead of it with nothing uncommitted passes silently, and that a modified tracked file is reported while an untracked one is not |
| `checks.cache-guard` | runs `scripts/cache-guard.sh` through `tests/cache-guard.sh`, against a fake `nix` that reports the active substituters and trusted-users and a fake `id`, with `script` giving the guard a terminal: that with no terminal a missing cache is listed with its fix and the guard exits 0 without writing `nix.conf`; that a trusted user answering `c` gets it merged into an existing `nix.conf` with a backup, `s` carries on and `a` exits 1; and that a user outside trusted-users is offered only `s`, which carries on, and `a`, which exits 1 |
| `checks.rebuild-gate` | runs `scripts/rebuild-gate.sh` through `tests/rebuild-gate.sh`, against fake `nix`, `nixos-rebuild`, `getent`, `readlink` and guards: that every mode runs the freshness, cache, pure and live checks, the build and the access check, in that order, before `nixos-rebuild <mode> --flake .#<host>`; that the arguments after the mode reach `nixos-rebuild`, and that no mode, or a leading flag, means `switch`; that `switch` and `test` exit 1 when the machine does not run the build or does not verify, and pass with a warning when only `nixos-rebuild` failed; and that `boot` and `dry-activate` neither read the live system nor verify, and exit with `nixos-rebuild`'s code |
| `checks.live-checks` | runs the census of `scripts/live-checks.sh` through `tests/live-checks.sh`, on this machine against a fake `sudo`: what it prints for a directory with entries, an empty one, a missing one and one it cannot list |
| `checks.sentinel` | runs `scripts/sentinel.sh` through `tests/sentinel.sh`, against a fake journal, `systemctl`, `nix-store` and mail: what each pass mails and what it learns |
| `checks.watch-alert` | runs `scripts/watch-alert.sh` through `tests/watch-alert.sh`, against a fake alert command and logger: which failing name alerts, which stays quiet and what is marked |
| `checks.watcher` | evaluates `watcher` through `tests/watcher.nix`, against a stand-in for cattleServer's module: the assertions on a site's addresses fire, and the alert command handed over is the wrapped one, with its table of machines |
| `checks.webstack` | extends the fixture host, in `tests/webstack.nix`, with the least that trips each `webStack` assertion, and checks that it fails with its own message; the fixture alone trips none |
| `checks.alerts` | extends the fixture host, in `tests/alerts.nix`, with the least that trips each `alerts` and `sentinel` assertion, and checks that it fails with its own message; the fixture alone trips none. It also checks that `alerts.mailCommand` carries `--passwordeval` with the path of `passwordFile`, and does not without it |
| `checks.postgresql` | extends the fixture host, in `tests/postgresql.nix`, with the least that trips each `postgresql` assertion, and checks that it fails with its own message; the fixture alone trips none. It also checks the order of the fixture's pg_hba (the admin rule, then `authRules`, then the catch-all with `scram` written as `scram-sha-256`), and that `postgresql-rename` exists only with `renames` or `roleRenames` and `postgresql-ensure` only with entries in `ensure` |
| `checks.deploy-lib` | checks what `lib/deploy.nix` and `lib/units.nix` make of the fixture host, in `tests/deploy-lib.nix`: that two hosts declaring the same deploy node throw, that an unset rollback is left out of the node, each app's unit and `/etc/deploy-gate/app-units`, and the exact lines the deploy gate's wrapper, its pins guard and its census check export |
| `checks.run-local` | checks the spec `lib/local.nix` writes for the fixture host, in `tests/run-local.nix`: its databases and the role each is paired with, each secret's path and value, the units and what each runs, its environment, environment file and working directory; then runs `scripts/run-local.sh` through `tests/run-local.sh`, against fake `initdb`, `pg_ctl`, `psql` and `createdb` and a fake shell in place of each app: the cluster on the declared port or `LOCAL_PG_PORT`, the role and owner of each database, the `PGHOST` and `PGPORT` each app gets, a `StateDirectory` moved under the run directory, the lines of an environment file that is a declared secret, the warning for one that is not, the skipped apps, the exit when there is nothing to run, and that `TERM` stops the apps and the cluster and removes the run directory; its last run is on the fixture's own spec |
| `checks.rate-limit` | evaluates an app's `rateLimit` through `webStack`'s own type, in `tests/rate-limit.nix`: what a `kind` fills in, that a number set by hand wins, that without a `kind` both numbers are still required, and that nginx gets them |
| `checks.vm` | evaluates the VM variant the `vm` module builds for the fixture host, in `tests/vm.nix`: the port each vhost gets from `portBase`, the firewall ports that opens, the `printf`, `chmod` and `chown` lines that write the secrets from `secretValues`, and that the manager gets the VM password only when the host serves apps. Evaluation only: the VM is not built |
| `checks.user` | evaluates the `user` module with home-manager on a minimal container system, in `tests/user.nix`: each `msmtp` assertion fires with its own message on the least that trips it, a user with a `passwordFile` trips none, and a user's groups are `baseGroups` and `native.extraGroups` together |
| `checks.modules-alone` | evaluates each module in `nixosModules/` on its own, on a minimal container system, through `tests/modules-alone.nix`. A module gets only the outside modules and arguments its entry in `needs` lists (`common` and `user`: home-manager; `common`: `inputs`), so one that uses another library module without importing it fails here instead of in a consumer that imports fewer modules than `checks.hosts` does. Evaluation only, like `hosts` |

`packages.postgresql-vm-test` is a VM test, outside `checks` like `sentinel-vm-test`: in `tests/postgresql-vm.nix` it boots the `postgresql` module with `authMode = "scram"` and checks that a role logs in over TCP with the password in its `passwordFile`, that new content there holds once `postgresql-ensure` restarts, that an empty file fails that unit and leaves the password as it was, and that an old database and role are renamed on boot before `postgresql-setup` creates the new names. Run it when `postgresql` changes, with `nix build .#postgresql-vm-test`.

`hosts` discards the string context on purpose, so nothing is built. A package that fails to compile is still invisible here.

**And one host is not a fleet.** The check only sees conflicts this repo's own configuration can produce, which is the narrow case. A module that unconditionally asserts `programs.nix-ld.enable = false` evaluates perfectly here — there is nothing to disagree with it — and breaks every consumer whose own module says `true`. Measured, and the reason an enable-shaped option may only ever turn something on.

`deploy.nodes` is still empty here, since no host in `hosts/` declares a `deployment`, so the **deploy** gate's wrapper, its node and `/etc/deploy-gate/app-units` are reached only through the fixture host, by `checks.fixture-apps` and `checks.deploy-lib`; the gate's script runs only in `checks.deploy-gate`, with the environment the wrapper would export written by hand. The **rebuild** gate is built for every host, so `rebuild-spartanWSL` is built and shellchecked.

Worth knowing before trusting a green check on a change to `lib/` or a module.

## When a module splits

`webstack` is split into three files, and any module that grows splits the same way:

| | |
| --- | --- |
| `webstack.nix` | the options, the module's own `config` (nginx, ACME, the tunnel, the units) and its assertions |
| `webstack/lib.nix` | what is pure — the app type, `mkVHost`, the holding page — as a function of `{ lib, pkgs }`; it never reads `config` |
| `webstack/integrations.nix` | what `webstack` writes into other modules: `postgresql.ensure`, `watcher.sites`, `vm.secretValues`, `age.secrets`. It is also the list of what this module demands of others, which `nix flake check` here cannot see |

None of the three pieces is required, and one appears only for a measured reason — a type that is half the file, a new bridge into another module — not for a line count. Turning `cfg` into NixOS options is the module's own job, so it stays in `<mod>.nix`. A split goes in a commit of its own, and the `toplevel` derivation, with the revision neutralised, must come out identical on every host of every consumer.

## Where things live

| | |
| --- | --- |
| `nixosModules/` | the product: options other flakes consume; a module that split keeps its pieces in `nixosModules/<mod>/` |
| `lib/` | `default.nix` keeps `nixFilesIn` and `appModules` and re-exports the rest, one file per job: `deploy.nix` (`mkPreDeployApps`, `mkDeployNodes`), `vm.nix` (`mkVmApps`), `local.nix` (`mkLocalRunApps`); `units.nix` (`unitOf`, `appUnitsOf`) takes no arguments, so `nixosModules/deployment.nix` imports it too |
| `scripts/` | the two gates, their guards, the database rename, the census (`live-checks`), `sentinel`, `watch-alert` and `run-local` |
| `hosts/` | this repo's own machines — currently one |
| `hmProfiles/` | per-user Home Manager profiles; searched via `hmProfiles.dirs`, and a consumer's own directory wins |

Secrets are deliberately absent. The agenix module reaches every host, but the recipients and the `.age` files live in the flake that declares the real machines: this one declares an example, and an example has no secrets to keep.
