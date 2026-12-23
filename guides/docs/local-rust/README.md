## 1. Running DeployEx and Monitored Rust Application locally

For local testing, the root path used for distribution releases and versions is `/tmp/deployex/bucket`. Let's create the required release folders:
```bash
export monitored_app_name=myrustapp
mkdir -p /tmp/deployex/bucket/dist/${monitored_app_name}
mkdir -p /tmp/deployex/bucket/versions/${monitored_app_name}/local/
```

It is important to note that for local deployments, DeployEx will use the path `/tmp/deployex/varlib` for local storage. This means you can delete the entire folder to reset any local version, history, or configurations.

## 2. Creating a Rust app (default name is `myrustapp`)

A Rust release is a single statically (or dynamically, against the runner image's glibc) linked binary, the same shape as a Go one - there is no separate interpreter or VM to find at run time, see [Foundation.Language.Rust](../../../apps/foundation/lib/foundation/language/rust.ex). DeployEx execs it directly as `bin/myrustapp` from the root of the release, so that is the one file a release has to produce.

```bash
cargo new myrustapp --bin
cd myrustapp
```

Replace `src/main.rs` with something that listens on the port DeployEx assigns it and answers a health check:
```rust
use std::env;
use std::io::{Read, Write};
use std::net::TcpListener;

fn main() {
    let port = env::var("PORT").unwrap();
    let listener = TcpListener::bind(format!("0.0.0.0:{port}")).unwrap();
    println!("myrustapp listening on :{port}");

    for stream in listener.incoming() {
        let mut stream = match stream {
            Ok(s) => s,
            Err(_) => continue,
        };
        let mut buf = [0u8; 1024];
        let _ = stream.read(&mut buf);
        let body = "ok\n";
        let response =
            format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{}", body.len(), body);
        let _ = stream.write_all(response.as_bytes());
    }
}
```

> [!ATTENTION]
> `PORT` is the environment variable DeployEx exports for the key named in `replica_ports` below - see "Adding a Rust Monitored Application". An application that reads a different variable name needs that name in `replica_ports` instead.

## 3. Generate a release

A Rust release is the binary itself, built for the OS and architecture DeployEx runs on, placed at `bin/<app_name>` in an otherwise empty release root:
```bash
cargo build --release
mkdir -p bin
cp target/release/myrustapp bin/
```

Pack the release and move it to the distributed folder, then publish the version:
```bash
export app_name=myrustapp
tar -czf ${app_name}-0.1.0.tar.gz bin
cp ${app_name}-0.1.0.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.0\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

## 4. Running DeployEx and deploy the app

### Adding a Rust Monitored Application

The default `dev` application for deployex is `myphoenixapp`. To add a Rust application to monitoring, update the `config/dev.exs` file:

```elixir
config :foundation,
  env: "local",
  var_path: "/tmp/deployex/varlib",
  monitored_app_log_path: "/tmp/deployex/varlog",
  applications: [
    %{
      name: "myrustapp",
      replicas: 1,
      language: "rust",
      deploy_rollback_timeout_ms: :timer.minutes(10),
      deploy_schedule_interval_ms: :timer.seconds(5),
      replica_ports: [%{key: "PORT", base: 4000}],
      env: [],
      monitoring: [],
      certificates: []
    }
  ]
```

> [!ATTENTION]
> Unlike the YAML file a release reads in production - where every one of these has a default, see [YAML Configuration](../yaml/README.md) - a raw map here gets none of them. `deploy_rollback_timeout_ms` and `deploy_schedule_interval_ms` default to `0` when missing, which ghosts the deploy before it ever has a chance to come up; `monitoring` and `certificates` are read directly off the map with no default either, and their absence crashes the GenServer that reads the application list. All four are required here even though none of them says anything Rust-specific.

### Running DeployEx

> [!ATTENTION]
> The file `config/dev.exs` contains defaults for local development. Note that these configurations only apply to development environments; production environments require configuration via YAML file.

Move back to the DeployEx project and run the command line:

```bash
iex --sname deployex --cookie cookie -S mix phx.server
...
[info] Full deploy instance: 1 sname: myrustapp-rut67e
[info] Initializing monitor server for sname: myrustapp-rut67e language: rust
[info] Ensure running requested for sname: myrustapp-rut67e version: 0.1.0
[info]  # Identified executable: /tmp/deployex/varlib/service/myrustapp/myrustapp-rut67e/current/bin/myrustapp
[info]  # Starting application
[info]  # Running sname: myrustapp-rut67e, monitoring pid = #PID<0.2372.0>, OS process = 48358 sname: myrustapp-rut67e
...
iex(deployex@hostname)1>
```

You should then see it respond on the port you gave it:
```bash
curl localhost:4001/health
ok
```

Visit [localhost:5001](http://localhost:5001/) and open the application: since a Rust process never joins OTP distribution, the instance shows as a plain OS process, with no node name and no mTLS status - there is no node to report either over. Leave this terminal running and open a new one to build and release a new version of the app.

## 5. Updating the application

A Rust app has no hot-upgrade mechanism - see `hot_upgrade_supported?/0` in the adapter - so every update is a full deployment: the running instance is terminated and the new one takes its place. Keep DeployEx running in another terminal, rebuild the binary and publish the next version:

```bash
export app_name=myrustapp
cargo build --release
cp target/release/${app_name} bin/
tar -czf ${app_name}-0.1.1.tar.gz bin
cp ${app_name}-0.1.1.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.1\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

DeployEx picks it up on its next `deploy_schedule_interval_ms` tick and replaces the running instance.

## 6. Readiness and liveness over HTTP

A Rust process has no OTP node for DeployEx to ask about its boot status, so `otp` readiness and liveness are refused when the YAML loads - see [Foundation.Language.Rust](../../../apps/foundation/lib/foundation/language/rust.ex). With no `readiness` section at all, as above, DeployEx uses `timeout`: the instance counts as ready once it has stayed up for `min_ready_ms`, whether or not it is actually serving anything.

> [!ATTENTION]
> `readiness: "http"` and `liveness: "http"` cannot be set from `config/dev.exs` the way the rest of this app's config is: they need a real `%Foundation.Yaml.Readiness{}`/`%Foundation.Yaml.Liveness{}` struct, which `config/dev.exs` cannot build - it is loaded before `foundation` itself is compiled, so the struct's module is not there yet. A production release gets these from the YAML file instead, parsed at runtime after DeployEx has booted, long after that ordering problem is gone - see the `readiness`/`liveness` section of [YAML Configuration](../yaml/README.md). `config/dev.exs` stays on the `timeout` default for every non-Elixir language for this reason.
