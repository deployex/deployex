# CHANGELOG (1.x.x)

## 1.2.3 🚀 (2026-12-29)

### Enhancements
 * [`PULL-PLACEHOLDER`](https://github.com/deployex/deployex/pull/PLACEHOLDER) Publish an OTP 29 variant of the container image, `ghcr.io/deployex/deployex:<tag>-otp29` and `:latest-otp29`, alongside the existing OTP 28 one (`:<tag>` / `:latest`, unchanged). The published image previously only matched OTP 28's toolchain (`devops/docker/Dockerfile`'s `BUILDER_IMAGE` default), so a team already building their own release on OTP 29 could not pull it and had to build DeployEx from source themselves, matching that OTP, just to use the container path at all

## 1.2.2 🚀 (2026-12-28)

### Backwards incompatible changes
 * [`PULL-526`](https://github.com/deployex/deployex/pull/526) `releases.yaml` no longer checks out the previous released tag to build alongside this one, which used to bake a hot-upgrade appup into every ordinary release by default. An already-released tag's own frozen `mix.lock` can't be fixed by retagging `main` onto it, which is exactly what broke this release's build three times chasing an unrelated Tailwind TLS issue. `hot_upgrade.yaml` already builds a hot-upgrade artifact for an explicit version pair on request; that is now the only way to get one, since ordinary releases ship with no appup baked in

### Enhancements
 * [`PULL-522`](https://github.com/deployex/deployex/pull/522) Add Node.js as a supported language

### Bug fixes
 * [`PULL-523`](https://github.com/deployex/deployex/pull/523) An application configured through a raw Elixir map instead of a YAML file (`config/dev.exs`, as every `local-*` guide sets up) stayed `:starting` forever for a non-BEAM language, since `Deployer.Engine.init_worker/1` skipped the readiness default `Foundation.Yaml.parse/1` already applies, leaving the `:otp` boot-status check a language with no node can never pass
 * [`PULL-524`](https://github.com/deployex/deployex/pull/524) Bump `mint` to 1.12.2 (`CVE-2026-155482`): 1.12.1 did not bound a response's declared `content-length`, letting an unbounded value burn CPU per HTTP/1 body fragment or HTTP/2 response
 * [`PULL-525`](https://github.com/deployex/deployex/pull/525) The 1.2.2 release build failed fetching Tailwind's standalone binary: 0.5.2 hardcoded `depth: 2` for its own TLS connection, which some GitHub Releases CDN edges' current certificate chain for tailwindcss's download host exceeds (`{bad_cert, max_path_length_reached}`), even though the same chain validates fine through curl and every other TLS client on the build host. Bump `tailwind` to 0.5.3, which dropped that `depth: 2` option upstream

## 1.2.1 🚀 (2026-12-24)

### Backwards incompatible changes
 * [`PULL-512`](https://github.com/deployex/deployex/pull/512) Apply this release as a full deployment, do not hot-upgrade into it. `Deployer.Monitor` and `Deployer.Engine.Worker` both gained a `non_beam_distribution_env` field, with no matching `code_change/3`/`upgrade_state/1` reshape for a process that keeps running across the upgrade; a node hot-upgraded from 1.2.0 would have that field missing from its state afterward, and the next read of it - in `Deployer.Status.Application`'s OTP-connectivity check, or `Deployer.Engine.Worker`'s own scheduled deploy tick - would raise `KeyError`
 * [`PULL-517`](https://github.com/deployex/deployex/pull/517) Apply this release as a full deployment for a second, independent reason: the pinned OTP patch version moved on both lines (28.5.0.8 to 28.5.0.11, 29.2 to 29.2.1), and `systools:make_relup/4` needs a matching ERTS relup entry for an OTP version jump that no release here ships

### Enhancements
 * [`PULL-512`](https://github.com/deployex/deployex/pull/512) Show the same "OTP connected"/"OTP not connected" indicator on the Applications dashboard for a non-BEAM application that opts into OTP distribution with the new `non_beam_distribution_env: true` YAML option (implemented for Rust only so far; rejected at YAML load time for every other language), using a plain `Node.connect/1` since there is no OTP application on that node to RPC into
 * [`PULL-514`](https://github.com/deployex/deployex/pull/514) Add `DEPLOYEX_OTP_TLS_ENABLED` (default `true`) to turn off mTLS for OTP distribution deployment-wide, in a built release (Docker, AWS/GCP/Azure installers) that previously forced it unconditionally with no opt-out. For a monitored non-BEAM app whose language has no TLS-capable distribution implementation to match DeployEx's own - setting it to `false` is a real trade-off, not a convenience switch: it also drops TLS for every BEAM-to-BEAM distribution connection DeployEx makes
 * [`PULL-515`](https://github.com/deployex/deployex/pull/515) Document how to add mutual TLS to a non-BEAM `distribution_env` process's distribution crate (one of the two options for the `DEPLOYEX_OTP_TLS_ENABLED` mTLS mismatch), and link the `rust-elixir-cluster` demo repository with a working `erl_dist_tls` implementation and an end-to-end `distribution_env` example
 * [`PULL-517`](https://github.com/deployex/deployex/pull/517) Bump the pinned OTP patch versions to the latest available on each line: 28.5.0.11 (from 28.5.0.8) and 29.2.1 (from 29.2)

### Bug fixes
 * [`PULL-511`](https://github.com/deployex/deployex/pull/511) Hot-upgrading an Elixir app built with no `config/runtime.exs` and no custom Config Provider crashed with a `FunctionClauseError` in `run_config_providers/2`, which assumed every release's `sys.config` has an `:elixir, :config_provider_init` entry; DeployEx caught the crash and left the app on its previous version, so hot upgrade never completed for this class of release. `run_config_providers/2` now returns the build-time `sys.config` unchanged when there is no `:config_provider_init` to resolve

## 1.2.0 🚀 (2026-12-23)

### Enhancements
 * [`PULL-493`](https://github.com/deployex/deployex/pull/493) Sort each app's instance list on the dashboard by uptime (oldest first), with a per-app click-to-reverse toggle - previously the order came from an undocumented OTP ordering further reshuffled by grouping running instances first, so it tracked neither name nor start time
 * [`PULL-506`](https://github.com/deployex/deployex/pull/506) Add Go as a supported language
 * [`PULL-507`](https://github.com/deployex/deployex/pull/507) Add Rust as a supported language
 * [`PULL-510`](https://github.com/deployex/deployex/pull/510) Reword README and AGENTS.md's opening sections, which still described DeployEx as BEAM-only (Elixir, Erlang, Gleam) even though it has supervised Python, Go and Rust as plain OS processes for several releases; AGENTS.md's Project Overview did not mention them at all

### Bug fixes
 * [`PULL-493`](https://github.com/deployex/deployex/pull/493) "Restart all" terminated every instance of an app one at a time, each termination blocking on that instance's own graceful shutdown before the next one even started; instances now terminate concurrently, bounded by the slowest one instead of their sum, with the trailing `Catalog.cleanup` call in that fan-out bounded by its own timeout so a stuck filesystem op cannot deadlock the Worker GenServer. Also fixes the notifications bell panel, which could not scroll past its item cap: the item list was missing `overflow`/`min-height`, and `Phoenix.LiveView.JS.toggle`'s default inline `display: block` silently overrode the panel's `display: flex`
 * [`PULL-509`](https://github.com/deployex/deployex/pull/509) The Applications dashboard rounded any monitored process using under 1 MB of resident memory down to "0 MB", indistinguishable from no reading at all - surfaced by a Rust binary with no runtime of its own using a few hundred KB, but the same for any language whose release is small enough. Adds a KB tier below the existing MB one

## 1.1.0 🚀 (2026-12-17)

### Backwards incompatible changes
 * [`PULL-475`](https://github.com/deployex/deployex/pull/475) Apply this release as a full deployment, do not hot-upgrade into it. `DeployexWeb.Cache` is removed from `DeployexWeb.Application`'s supervision tree (its only caller was deleted earlier and nothing calls it anymore), a supervision tree change the hot-upgrade checklist requires checking against the generated appup rather than assuming, and that check was not run
 * [`PULL-477`](https://github.com/deployex/deployex/pull/477) The Helm chart's `deployexConfig.strict_readiness` now defaults to `true`: an application with `replica_ports` configured but no explicit `readiness` section fails to load instead of silently defaulting to an OTP-only check, which `PULL-440` could only warn about. A host install is unaffected (`strict_readiness` defaults to `false` in `deployex.yaml` directly); a chart user hitting this sets `readiness: {type: otp}` on the application to keep the boot-only check as an explicit choice, or sets `strict_readiness: false` to go back to the warning-only default

### Enhancements
 * [`PULL-476`](https://github.com/deployex/deployex/pull/476) Expose each app's readiness config (`type`, whether it checks application health) in the Agent API's `AppSnapshot`, and flag it as a problem on the Applications dashboard when an app has `replica_ports` configured but readiness still resolves to the implicit otp-boot-only default. Previously the only signal was a one-time log line (`PULL-440`); neither the dashboard nor the Agent API could tell
 * [`PULL-481`](https://github.com/deployex/deployex/pull/481) Log one audit line for each mutating action a signed-in dashboard user takes - restarting an instance, an app or DeployEx itself, clearing ghosted versions, setting an app's mode, applying a pending config change, opening a Terminal shell, and running a hot upgrade - mirroring the Agent API's own `audit/5` line for `operate` calls. Previously only Agent API token calls left a record; a dashboard admin's actions left none
 * [`PULL-482`](https://github.com/deployex/deployex/pull/482) Document why `Foundation.OnePassword.Cli.collect/4` is a plain `receive` loop rather than a supervised GenServer: it runs inside `Config.Provider.load/2`, during release boot, before the release's supervision tree exists. Comment only, no behavior change
 * [`PULL-484`](https://github.com/deployex/deployex/pull/484) Link `agent-api-mcp` and `observer-web-mcp` from `llms.txt`, `README.md` and the agent-api guide - both already wrap this repo's own Agent API as MCP tools and are published, but nothing here said so
 * [`PULL-486`](https://github.com/deployex/deployex/pull/486) Bump `oban` to 2.24.3 and `oban_web` to 2.13.4
 * [`PULL-487`](https://github.com/deployex/deployex/pull/487) Make `Sentinel.Config.Watcher` skip `shutdown_timeout_ms` and `crash_dump` explicitly instead of relying on `struct/2`'s silent key-filtering - a dynamic config change to either field was already a harmless no-op (both are read fresh from `Catalog.applications()` where they're used), but nothing in the code said that was intentional
 * [`PULL-489`](https://github.com/deployex/deployex/pull/489) Add `haproxy.applicationReplicas` and `haproxy.applicationBasePort` to the Helm chart, so resizing the default HAProxy backend is one number instead of hand-edited `server` lines that are easy to get out of sync with `deployexConfig.applications[].replicas`
 * [`PULL-490`](https://github.com/deployex/deployex/pull/490) Verify the built `exec-port` binary actually links and runs on the target glibc in `pr-ci.yaml` and both release builds of `hot_upgrade.yaml`, matching the check `PULL-474` already added to `releases.yaml`, `testing-release.yaml` and the Docker builder stage

### Bug fixes
 * [`PULL-474`](https://github.com/deployex/deployex/pull/474) Bump `erlexec` to 2.6.8 and force `exec-port` to be built from source (`REBUILD_ERLEXEC=1`) in the Docker builder stage, the release, testing-release and hot-upgrade pipelines, and PR CI. `erlexec`'s precompiled `exec-port` binary is built against whatever glibc GitHub's floating `ubuntu-latest` runner happens to have on the day of that release, not against this project's pinned `ubuntu-24.04`; the previous attempt at this same bump ([`PULL-473`](https://github.com/deployex/deployex/pull/473)) shipped a precompiled binary requiring `GLIBC_2.42`, which failed to boot on `ubuntu-24.04`'s glibc 2.39, and was reverted. Also bumps `postgrex` to 0.23.1 (`CVE-2026-151446`): 0.23.0 did not enforce channel binding on SCRAM authentication even when the server required it
 * [`PULL-475`](https://github.com/deployex/deployex/pull/475) Drop a monitored node's cached OTP, Elixir, Phoenix and DB version on disconnect, the same as the existing `urls`/`logo` caches on the same code path - previously a node that reconnected with a different version (a full redeploy, or a hot upgrade changing Phoenix or the DB driver) kept showing the old one until DeployEx itself restarted. Also removes `DeployexWeb.Cache`, a supervised GenServer and ETS table with no remaining caller, and bumps `mint`/`hpax` to clear two `mix hex.audit` advisories on both, transitive through `finch`
 * [`PULL-478`](https://github.com/deployex/deployex/pull/478) Bump `phoenix_live_view` to 1.2.17 to resolve two hex.audit advisories (CVE-2026-147458, CVE-2026-144882), pulling in matching patch bumps of `phoenix`, `bandit`, `plug` and `websock`
 * [`PULL-480`](https://github.com/deployex/deployex/pull/480) Retry `Sentinel.Logs.Server`'s setup of a newly deployed instance's log tailing, instead of giving up on it forever the first time its log files are not there yet. `:new_deploy` fires as soon as a deployment starts, before the OS process (and the files it will write to) exists; under enough concurrent deploys - several applications, several instances each - that race was lost often enough that some running instances silently and permanently never showed up as a Logs page source
 * [`PULL-483`](https://github.com/deployex/deployex/pull/483) Add a `checksum/account-name` pod-template annotation to the Helm chart's StatefulSet, covering `deployexConfig.account_name`. Every other `deployex.yaml` setting is read again by DeployEx itself and needs no such annotation, but `account_name` feeds `Foundation.ConfigProvider.Env.Config`, which runs once at boot; a chart user who changed it with `helm upgrade` alone kept the old value - every application looping `{:error, :enoent}` against the old storage path - until something else happened to replace the pod
 * [`PULL-485`](https://github.com/deployex/deployex/pull/485) Cache the applications list as a name-keyed map in `Catalog.Local.node_info/1`, instead of a linear scan per call. The Logs and Terminal pages both call it once per instance they list, so on a single DeployEx pod with many distinct monitored apps, that scan turned those two pages' load time into seconds while every other page stayed fast
 * [`PULL-488`](https://github.com/deployex/deployex/pull/488) Stop `Sentinel.Logs.Server`'s `tail -F` OS processes, and delete their ETS tables, for an application removed from `deployex.yaml`. `Host.Terminal.new/1`'s returned pid was never kept anywhere, so nothing could ever stop these terminals; on an application removal they, their underlying OS processes and their log tables ran forever, for as long as the DeployEx node itself stayed up
 * [`PULL-492`](https://github.com/deployex/deployex/pull/492) Resolve `exec-port`'s path from `mix.lock` instead of globbing `erlexec-*` in `releases.yaml`'s and `hot_upgrade.yaml`'s build jobs - a CI script fix only, no dependency change. Both jobs build the previous release first without cleaning `_build`, so the first release pinning a different `erlexec` version than the one before it (2.6.3 for 1.0.1, 2.6.8 for 1.1.0) left two matching `erlexec-*/priv/exec-port` paths for the glob `PULL-474` added, and `ldd` failed to open the resulting multi-path string with an embedded newline. This is why the `1.1.0` tag points at this commit rather than `PULL-491`'s: the first attempt to build and publish the 1.1.0 release failed on this bug, so the tag was moved here once it was fixed

## 1.0.1 🚀 (2026-12-11)

### Backwards incompatible changes

 * [`PULL-439`](https://github.com/deployex/deployex/pull/439) `account_name` is now required in `deployex.yaml`/the Helm chart's `deployexConfig`. A deployment that left it blank never deployed any version, looping `{:error, :enoent}` forever with no crash and no error pointing at the real cause; it now fails at startup (or at `helm install`/`helm upgrade`) with a clear message instead. Set `account_name` if you were not already.

### Enhancements

 * [`PULL-433`](https://github.com/deployex/deployex/pull/433) Add an Azure Blob Storage release adapter, alongside the existing S3, GCP Storage and local adapters
 * [`PULL-440`](https://github.com/deployex/deployex/pull/440) Warn, once per application per config load, when it has no `readiness` section. The default (`type: otp`) only checks that the application booted, not that it can answer a request - a release that boots but answers every request with an error is promoted anyway, since nothing catches that without an explicit `http` or function readiness check.
 * [`PULL-454`](https://github.com/deployex/deployex/pull/454) Sign release artifacts with Ed25519, and have `deployex.sh` verify the signature of `checksum.txt` against a pinned public key before trusting any hash it contains
 * [`PULL-456`](https://github.com/deployex/deployex/pull/456) Verify a monitored application's release and `current.json` against its own Ed25519 public key, with the new `release_public_key` entry in `deployex.yaml`
 * [`PULL-459`](https://github.com/deployex/deployex/pull/459) Sign the published multi-arch `ghcr.io` image with cosign, keyless via GitHub's OIDC token through Sigstore
 * [`PULL-464`](https://github.com/deployex/deployex/pull/464) Keep the `.appup` and `jellyfish.json` of every hot upgrade next to its relup, so the audit trail includes what code actually shipped, not just what the relup script did to it
 * [`PULL-465`](https://github.com/deployex/deployex/pull/465) Every monitored application now starts with `ERL_CRASH_DUMP` pointed at its own path under `var_path`, named by its sname. Without it a crash dump silently failed to write at all in a container, where the process's default working directory is not writable. The three most recent dumps of each application are kept, and the Crashdump page of Observer Web lists them in the dashboard. The new `crash_dump` section of an application sets how many are kept (`keep`) and turns the dump off (`enabled: false`), for an application that must not leave its memory on disk.
 * [`PULL-467`](https://github.com/deployex/deployex/pull/467) Serve Observer Web's JSON API under `/v1/observer` of the Agent API, for DeployEx and every monitored application, with a new `inspect` scope for what a traced call or a crash dump's process holds
 * [`PULL-469`](https://github.com/deployex/deployex/pull/469) Give DeployEx's own crash dump a path too: `ERL_CRASH_DUMP` on a host's systemd service and in a container's entrypoint, next to the one `PULL-465` gave each monitored application
 * [`PULL-473`](https://github.com/deployex/deployex/pull/473) Bump `observer_web` to 1.4.0, `oban_web` and `swoosh` to their latest patch releases, and OTP to 29.2

### Bug fixes
 * [`PULL-427`](https://github.com/deployex/deployex/pull/427) Scope the release job's artifact download to the files it actually publishes, instead of every artifact in the run, one of which failing a flaky download broke the release even though every build had succeeded
 * [`PULL-432`](https://github.com/deployex/deployex/pull/432) Pin the Docker builder image to the OTP 28 release toolchain. It had drifted from `devops/releases/otp-28/.tool-versions`, so a hot upgrade into the published `ghcr.io` image was refused for running a different ERTS patch
 * [`PULL-434`](https://github.com/deployex/deployex/pull/434) `GcpStorage` downloads a release under its download path, not to it, matching the `S3` adapter - the GCP adapter failed every deploy with `{:error, :enotdir}`
 * [`PULL-435`](https://github.com/deployex/deployex/pull/435) Ignore a rollback timeout once the running report already closed its window, instead of ghosting the version that just became ready and leaving the instance empty
 * [`PULL-436`](https://github.com/deployex/deployex/pull/436) Guard release downloads against a non-2xx response, instead of treating any HTTP response as a successful download
 * [`PULL-442`](https://github.com/deployex/deployex/pull/442) Bump `yaml_elixir` to 2.13.0 (CVE-2026-140436)
 * [`PULL-452`](https://github.com/deployex/deployex/pull/452) Raise immediately, naming the real cause, on a missing or invalid YAML config at boot, instead of booting anyway and crashing moments later with an unrelated error
 * [`PULL-453`](https://github.com/deployex/deployex/pull/453) Fix the YAML guide's `log_format` entry, which claimed a monitored application's log lines carry a `service` field with `monitored_app_log_stdout` on. They do not; only DeployEx's own lines get that treatment.
 * [`PULL-457`](https://github.com/deployex/deployex/pull/457) Bump `phoenix_live_view` to 1.2.16 (CVE-2026-144442)
 * [`PULL-461`](https://github.com/deployex/deployex/pull/461) A torn or otherwise invalid `current.json` (an interrupted save, a storage backend without read-after-write consistency) no longer crashes an application's deploy worker on every scheduled check. It is logged and treated as no version available, the same as a `current.json` that cannot be read at all.
 * [`PULL-462`](https://github.com/deployex/deployex/pull/462) Clean up the instance directory of a release that fails to download or unpack, instead of leaking a new one on every scheduled retry.
 * [`PULL-463`](https://github.com/deployex/deployex/pull/463) Bump `phoenix` to 1.8.18 (CVE-2026-121807)
 * [`PULL-470`](https://github.com/deployex/deployex/pull/470) Bump `decimal` to 3.2.1 (CVE-2026-137152)

## 1.0.0 🚀 (2026-11-29)

### Backwards incompatible changes from 0.10.0

#### Hotupgrade
 * [`PULL-337`](https://github.com/deployex/deployex/pull/337) Apply this release as a full deployment, do not hot-upgrade from `0.10.0`. Bumping Erlang or Elixir is a full deployment, not a hot upgrade, and this release moves the toolchain to `28.5.0.8` with Elixir `1.19.7`, and to `29.1.2` with Elixir `1.20.5`. The config providers also changed, and they run on the node in its current version.

#### Installer Actions
 1. [`PULL-336`](https://github.com/deployex/deployex/pull/336) The repository moved to the `deployex` organization, and `deployex.sh` downloads the releases from there by default. It also installs from a private S3 bucket ([`PULL-331`](https://github.com/deployex/deployex/pull/331)) and on arm64 hosts ([`PULL-334`](https://github.com/deployex/deployex/pull/334)). Update the script before installing this release:
 ```bash
 rm deployex.sh
 wget https://github.com/deployex/deployex/releases/download/1.0.0/deployex.sh
 chmod a+x deployex.sh
 ./deployex.sh --install
 ```

#### Monitored applications
 * [`PULL-354`](https://github.com/deployex/deployex/pull/354) An application with no `readiness` section in `deployex.yaml` is now ready when its node answers over OTP distribution that it booted, and no longer when its OS process stayed up for `min_ready_ms`. Add `readiness` with `type: "timeout"` to keep the previous behavior.
 * [`PULL-365`](https://github.com/deployex/deployex/pull/365) The hot upgrade of an Erlang application is detected from the `jellyfish.json` of its release, as for Elixir. Build the release with [rebar3_jellyfish_plugin](https://github.com/deployex/rebar3_jellyfish_plugin), a release built with `rebar3_appup_plugin` is deployed in full.
 * [`PULL-388`](https://github.com/deployex/deployex/pull/388) An application that stops by itself with no error is started again. Before, one that ended with exit code 0 stayed down.
 * [`PULL-402`](https://github.com/deployex/deployex/pull/402) An application that is stopped gets `shutdown_timeout_ms` to stop by itself, 5 seconds by default, before it is killed. Set it to `0` to kill it at once, as before.

### Bug fixes
 * [`PULL-310`](https://github.com/deployex/deployex/pull/310) Show normalized CPU percentage in the system bar
 * [`PULL-312`](https://github.com/deployex/deployex/pull/312) Bump mint to 1.10.1 (CVE-2026-82672)
 * [`PULL-313`](https://github.com/deployex/deployex/pull/313) Make the log panel readable in dark mode
 * [`PULL-315`](https://github.com/deployex/deployex/pull/315) Set RELEASE_COOKIE for elixir apps
 * [`PULL-318`](https://github.com/deployex/deployex/pull/318) Ghost a hot upgrade whose pre_command fails, run it without blocking
 * [`PULL-319`](https://github.com/deployex/deployex/pull/319) Quote app env values and the DeployEx cookie in shell commands
 * [`PULL-320`](https://github.com/deployex/deployex/pull/320) Report a node that cannot be reached instead of crashing
 * [`PULL-321`](https://github.com/deployex/deployex/pull/321) Keep a running app up after an engine worker restart
 * [`PULL-322`](https://github.com/deployex/deployex/pull/322) Keep the monitored app on restart after a rollback
 * [`PULL-323`](https://github.com/deployex/deployex/pull/323) Keep DeployEx's variables out of the monitored app's environment
 * [`PULL-325`](https://github.com/deployex/deployex/pull/325) Paste once and give the IEx terminal a fixed PTY size
 * [`PULL-326`](https://github.com/deployex/deployex/pull/326) Deploy fully when a crash-looping app blocks a hot upgrade
 * [`PULL-327`](https://github.com/deployex/deployex/pull/327) Keep the previous version through a restarted rollback window
 * [`PULL-328`](https://github.com/deployex/deployex/pull/328) Keep the rollback window through restarts and replica changes
 * [`PULL-336`](https://github.com/deployex/deployex/pull/336) Move repository URLs to the deployex org
 * [`PULL-340`](https://github.com/deployex/deployex/pull/340) Bring every instance to the target version
 * [`PULL-342`](https://github.com/deployex/deployex/pull/342) Correct hot-upgrade CI coverage and Jellyfish output claims
 * [`PULL-368`](https://github.com/deployex/deployex/pull/368) Fix hex audit: bump idna to 8.0.0
 * [`PULL-370`](https://github.com/deployex/deployex/pull/370) Fix hex audit: bump phoenix to 1.8.17, phoenix_live_view to 1.2.15
 * [`PULL-380`](https://github.com/deployex/deployex/pull/380) Load the consolidated protocols of the release
 * [`PULL-381`](https://github.com/deployex/deployex/pull/381) Show only the urls an instance listens on, and ease the local setup
 * [`PULL-382`](https://github.com/deployex/deployex/pull/382) Read the development sign-in credentials at compile time
 * [`PULL-387`](https://github.com/deployex/deployex/pull/387) Ignore the jellyfish.json of another upgrade when checking a release
 * [`PULL-388`](https://github.com/deployex/deployex/pull/388) Start again an application that stopped by itself with no error
 * [`PULL-389`](https://github.com/deployex/deployex/pull/389) Deploy in full a release that brings another runtime
 * [`PULL-393`](https://github.com/deployex/deployex/pull/393) Cap the limit of open files of an application at one million
 * [`PULL-397`](https://github.com/deployex/deployex/pull/397) Send a notification once when DeployEx nodes are connected
 * [`PULL-406`](https://github.com/deployex/deployex/pull/406) Flaky lock_test.exs and logs server_test.exs assertions
 * [`PULL-414`](https://github.com/deployex/deployex/pull/414) Truncate long names in app, fleet, and version tables
 * [`PULL-419`](https://github.com/deployex/deployex/pull/419) Connect to a peer whose address resolves back to several names
 * [`PULL-420`](https://github.com/deployex/deployex/pull/420) Create the log directory of an application when DeployEx starts

### Enhancements
 * [`PULL-311`](https://github.com/deployex/deployex/pull/311) Label anonymous processes and LiveViews with Process.set_label/1
 * [`PULL-314`](https://github.com/deployex/deployex/pull/314) GitHub SSO via assent, with email allowlist
 * [`PULL-316`](https://github.com/deployex/deployex/pull/316) Support running behind a TLS-terminating proxy
 * [`PULL-317`](https://github.com/deployex/deployex/pull/317) Terraform-driven DeployEx self-upgrade (in-place)
 * [`PULL-324`](https://github.com/deployex/deployex/pull/324) Prune old releases with a configurable retention
 * [`PULL-329`](https://github.com/deployex/deployex/pull/329) Send pre_command_failed and version_ghosted events
 * [`PULL-330`](https://github.com/deployex/deployex/pull/330) Make the auth config upgradable at runtime
 * [`PULL-331`](https://github.com/deployex/deployex/pull/331) Install and upgrade DeployEx from a private S3 bucket
 * [`PULL-332`](https://github.com/deployex/deployex/pull/332) Read-only HTTP and stream API on its own port
 * [`PULL-333`](https://github.com/deployex/deployex/pull/333) Add the operate scope to restart, clear ghosts and set the mode
 * [`PULL-334`](https://github.com/deployex/deployex/pull/334) Build and publish arm64 releases
 * [`PULL-335`](https://github.com/deployex/deployex/pull/335) Serve log history and live log streams
 * [`PULL-337`](https://github.com/deployex/deployex/pull/337) Update dependencies and the OTP/Elixir toolchain
 * [`PULL-338`](https://github.com/deployex/deployex/pull/338) Refresh the dashboard
 * [`PULL-339`](https://github.com/deployex/deployex/pull/339) Run mix hex.audit in the static analysis job
 * [`PULL-343`](https://github.com/deployex/deployex/pull/343) Add configurable application readiness
 * [`PULL-352`](https://github.com/deployex/deployex/pull/352) Show the self-upgrade progress on the page and in the bell
 * [`PULL-353`](https://github.com/deployex/deployex/pull/353) Bump dependencies, add Dependabot
 * [`PULL-354`](https://github.com/deployex/deployex/pull/354) Default application readiness to otp
 * [`PULL-355`](https://github.com/deployex/deployex/pull/355) Bump actions/upload-artifact from 4 to 7
 * [`PULL-356`](https://github.com/deployex/deployex/pull/356) Bump actions/cache from 4 to 6
 * [`PULL-357`](https://github.com/deployex/deployex/pull/357) Bump actions/download-artifact from 4 to 8
 * [`PULL-358`](https://github.com/deployex/deployex/pull/358) Add HTTP readiness probe
 * [`PULL-359`](https://github.com/deployex/deployex/pull/359) Add custom function readiness probe over OTP
 * [`PULL-360`](https://github.com/deployex/deployex/pull/360) Add otp and http liveness probes for monitored applications
 * [`PULL-361`](https://github.com/deployex/deployex/pull/361) Show readiness and liveness status on the dashboard
 * [`PULL-363`](https://github.com/deployex/deployex/pull/363) Bump plug to fix a multipart parsing advisory
 * [`PULL-364`](https://github.com/deployex/deployex/pull/364) Drop dead phx.digest step from assets.deploy
 * [`PULL-365`](https://github.com/deployex/deployex/pull/365) Unify Erlang/Elixir hot-upgrade detection on jellyfish.json
 * [`PULL-366`](https://github.com/deployex/deployex/pull/366) Migrate generic hot-upgrade reference to beam-hotupgrades
 * [`PULL-367`](https://github.com/deployex/deployex/pull/367) Fix monitored-app env.sh.eex snippets in local-elixir* guides
 * [`PULL-371`](https://github.com/deployex/deployex/pull/371) Let a release ask for config_change/3 after a hot upgrade
 * [`PULL-372`](https://github.com/deployex/deployex/pull/372) Serve digested assets and reload them on self-upgrade
 * [`PULL-373`](https://github.com/deployex/deployex/pull/373) Read secrets from 1Password for DeployEx and monitored apps
 * [`PULL-374`](https://github.com/deployex/deployex/pull/374) Keep the relup of a hot upgrade with the version history
 * [`PULL-375`](https://github.com/deployex/deployex/pull/375) Refresh the secrets of an application on a hot upgrade
 * [`PULL-377`](https://github.com/deployex/deployex/pull/377) Move the version on traces and logs in the relup
 * [`PULL-378`](https://github.com/deployex/deployex/pull/378) Keep Broadway pipelines and Oban jobs out of the way while the code is replaced
 * [`PULL-379`](https://github.com/deployex/deployex/pull/379) Update ex_aws and ex_aws_s3 for their security advisories
 * [`PULL-383`](https://github.com/deployex/deployex/pull/383) Say who DeployEx is for, and that a hot upgrade is a choice
 * [`PULL-384`](https://github.com/deployex/deployex/pull/384) Say what each release cadence gets from DeployEx
 * [`PULL-385`](https://github.com/deployex/deployex/pull/385) Describe the Erlang flow without the plugin it no longer uses
 * [`PULL-386`](https://github.com/deployex/deployex/pull/386) What a hot upgrade leaves to the application
 * [`PULL-390`](https://github.com/deployex/deployex/pull/390) Build the Erlang release of the local guide in prod mode
 * [`PULL-391`](https://github.com/deployex/deployex/pull/391) Report a pipeline that could not be started after a hot upgrade
 * [`PULL-392`](https://github.com/deployex/deployex/pull/392) A trial of DeployEx in a container and as a Kubernetes pod, with nginx in front
 * [`PULL-395`](https://github.com/deployex/deployex/pull/395) Write the logs of DeployEx as JSON, as an option
 * [`PULL-396`](https://github.com/deployex/deployex/pull/396) HAProxy in front of the application in the container trial, in place of nginx
 * [`PULL-398`](https://github.com/deployex/deployex/pull/398) Find the other DeployEx nodes with a DNS query and connect to them
 * [`PULL-399`](https://github.com/deployex/deployex/pull/399) Deploy an application on one DeployEx node at a time
 * [`PULL-400`](https://github.com/deployex/deployex/pull/400) A Fleet page with the connected DeployEx nodes, their versions and deployment locks
 * [`PULL-401`](https://github.com/deployex/deployex/pull/401) Long node names for DeployEx and its applications, as an option
 * [`PULL-402`](https://github.com/deployex/deployex/pull/402) Give an application time to stop before it is killed
 * [`PULL-403`](https://github.com/deployex/deployex/pull/403) Admin and read-only access to the dashboard
 * [`PULL-404`](https://github.com/deployex/deployex/pull/404) Sign in with the identity of Cloudflare Access
 * [`PULL-405`](https://github.com/deployex/deployex/pull/405) Apply a change of the YAML as soon as it is seen, as an option
 * [`PULL-411`](https://github.com/deployex/deployex/pull/411) Add a directory secrets adapter for Kubernetes, ESO and Vault
 * [`PULL-412`](https://github.com/deployex/deployex/pull/412) Add a Prometheus /metrics endpoint
 * [`PULL-413`](https://github.com/deployex/deployex/pull/413) Detect the container runtime and show it on the host card
 * [`PULL-418`](https://github.com/deployex/deployex/pull/418) Add a Helm chart for Kubernetes, a StatefulSet with a PVC per pod
 * [`PULL-423`](https://github.com/deployex/deployex/pull/423) Show the database server version alongside OTP/Elixir/Phoenix
 * [`PULL-424`](https://github.com/deployex/deployex/pull/424) Show the Oban jobs of an application with Oban Web
 * [`PULL-425`](https://github.com/deployex/deployex/pull/425) Publish a multi-arch DeployEx image to ghcr.io alongside the host binaries
 * [`PULL-426`](https://github.com/deployex/deployex/pull/426) Bump jellyfish and observer_web to 1.0.0

# Host Binaries Available

This release includes binaries for the following Ubuntu versions:

 * Ubuntu 24.04 with OTP 28 - [deployex-ubuntu-24.04-otp-28.tar.gz](https://github.com/deployex/deployex/tree/main/devops/releases/otp-28/.tool-versions)
 * Ubuntu 24.04 with OTP 29 - [deployex-ubuntu-24.04-otp-29.tar.gz](https://github.com/deployex/deployex/tree/main/devops/releases/otp-29/.tool-versions)
 * Ubuntu 24.04 arm64 with OTP 28 - [deployex-ubuntu-24.04-arm64-otp-28.tar.gz](https://github.com/deployex/deployex/tree/main/devops/releases/otp-28/.tool-versions)
 * Ubuntu 24.04 arm64 with OTP 29 - [deployex-ubuntu-24.04-arm64-otp-29.tar.gz](https://github.com/deployex/deployex/tree/main/devops/releases/otp-29/.tool-versions)

 You can use these pre-built binaries, or you can build your own if preferred.

# Container Image

A multi-arch (amd64/arm64) image is also published to [`ghcr.io/deployex/deployex`](https://github.com/deployex/deployex/pkgs/container/deployex), tagged with this version and with `latest`.
The [Helm chart](https://github.com/deployex/deployex/tree/main/charts/deployex) uses it by default.

# Previous Releases

 * [0.10.0 🚀 (2026-09-08)](https://github.com/deployex/deployex/blob/0.10.0/CHANGELOG.md)
 * [0.9.14 🚀 (2026-09-08)](https://github.com/thiagoesteves/deployex/blob/0.9.14/CHANGELOG.md)
 * [0.9.13 🚀 (2026-08-14)](https://github.com/thiagoesteves/deployex/blob/0.9.13/CHANGELOG.md)
 * [0.9.12 🚀 (2026-08-12)](https://github.com/thiagoesteves/deployex/blob/0.9.12/CHANGELOG.md)
 * [0.9.11 🚀 (2026-08-12)](https://github.com/thiagoesteves/deployex/blob/0.9.11/CHANGELOG.md)
 * [0.9.10 🚀 (2026-08-10)](https://github.com/thiagoesteves/deployex/blob/0.9.10/CHANGELOG.md)
 * [0.9.9 🚀 (2026-08-07)](https://github.com/thiagoesteves/deployex/blob/0.9.9/CHANGELOG.md)
 * [0.9.8 🚀 (2026-08-06)](https://github.com/thiagoesteves/deployex/blob/0.9.8/CHANGELOG.md)
 * [0.9.7 🚀 (2026-07-21)](https://github.com/thiagoesteves/deployex/blob/0.9.7/CHANGELOG.md)
 * [0.9.6 🚀 (2026-07-14)](https://github.com/thiagoesteves/deployex/blob/0.9.6/CHANGELOG.md)
 * [0.9.5 🚀 (2026-07-08)](https://github.com/thiagoesteves/deployex/blob/0.9.5/CHANGELOG.md)
 * [0.9.4 🚀 (2026-06-22)](https://github.com/thiagoesteves/deployex/blob/0.9.4/CHANGELOG.md)
 * [0.9.3 🚀 (2026-06-17)](https://github.com/thiagoesteves/deployex/blob/0.9.3/CHANGELOG.md)
 * [0.9.2 🚀 (2026-06-15)](https://github.com/thiagoesteves/deployex/blob/0.9.2/CHANGELOG.md)
 * [0.9.1 🚀 (2026-05-15)](https://github.com/thiagoesteves/deployex/blob/0.9.1/CHANGELOG.md)
 * [0.9.0 🚀 (2026-04-01)](https://github.com/thiagoesteves/deployex/blob/0.9.0/CHANGELOG.md)
 * [0.8.0 🚀 (2025-11-20)](https://github.com/thiagoesteves/deployex/blob/0.8.0/CHANGELOG.md)
 * [0.7.3 🚀 (2025-10-28)](https://github.com/thiagoesteves/deployex/blob/0.7.3/CHANGELOG.md)
 * [0.7.2 🚀 (2025-10-16)](https://github.com/thiagoesteves/deployex/blob/0.7.2/CHANGELOG.md)
 * [0.7.1 🚀 (2025-10-15)](https://github.com/thiagoesteves/deployex/blob/0.7.1/CHANGELOG.md)
 * [0.7.0 🚀 (2025-10-07)](https://github.com/thiagoesteves/deployex/blob/0.7.0/CHANGELOG.md)
 * [0.6.1 🚀 (2025-08-29)](https://github.com/thiagoesteves/deployex/blob/0.6.1/CHANGELOG.md)
 * [0.6.0 🚀 (2025-08-22)](https://github.com/thiagoesteves/deployex/blob/0.6.0/CHANGELOG.md)
 * [0.5.2 🚀 (2025-06-13)](https://github.com/thiagoesteves/deployex/blob/0.5.2/CHANGELOG.md)
 * [0.5.1 🚀 (2025-06-03)](https://github.com/thiagoesteves/deployex/blob/0.5.1/CHANGELOG.md)
 * [0.5.0 🚀 (2025-05-27)](https://github.com/thiagoesteves/deployex/blob/0.5.0/CHANGELOG.md)
 * [0.4.2 🚀 (2025-05-13)](https://github.com/thiagoesteves/deployex/blob/0.4.2/CHANGELOG.md)
 * [0.4.1 🚀 (2025-04-25)](https://github.com/thiagoesteves/deployex/blob/0.4.1/CHANGELOG.md)
 * [0.4.0 🚀 (2025-04-23)](https://github.com/thiagoesteves/deployex/blob/0.4.0/CHANGELOG.md)
 * [0.3.4 🚀 (2025-04-14)](https://github.com/thiagoesteves/deployex/blob/0.3.4/CHANGELOG.md)
 * [0.2.0 🚀 (2024-05-23)](https://github.com/thiagoesteves/deployex/blob/0.2.0/CHANGELOG.md)
 * [0.1.0 🚀 (2024-05-06)](https://github.com/thiagoesteves/deployex/blob/0.1.0/changelog.md)