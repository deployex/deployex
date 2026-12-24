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

## 7. Joining OTP distribution (`non_beam_distribution_env`)

A Rust process never joins OTP distribution on DeployEx's side - `otp` readiness, `otp`
liveness and hot upgrade stay unavailable for it regardless of this setting, see
[Foundation.Language.Rust](../../../apps/foundation/lib/foundation/language/rust.ex). But the
process is free to join the cluster on its own terms, as a hidden node, to exchange
application-level messages with the BEAM applications DeployEx also runs - the same cluster a
Rustler-based NIF would share, without sharing its VM.

Set `non_beam_distribution_env: true` on the application (in the YAML file, see the
[YAML Configuration](../yaml/README.md) guide, or as a key in the `config/dev.exs` map above)
and DeployEx exports `RELEASE_COOKIE` and `RELEASE_NODE` to the process the same way it does for
a BEAM release. With DeployEx running on short names, the default, `RELEASE_NODE` is a bare
short name - the BEAM gets the host part from its own `-sname` flag, which a Rust binary has no
equivalent of, so the binary has to append `@<host>` itself (for example via `hostname -s`)
before parsing it as a node name and starting distribution with a crate such as
[`erl_dist`](https://crates.io/crates/erl_dist) - see the
[rust-elixir-cluster](https://github.com/deployex/rust-elixir-cluster) demo for a worked
example, joining the cluster and exchanging messages with an Elixir node. With
`DEPLOYEX_NODE_HOST` set, DeployEx runs on
long names instead, and `RELEASE_NODE` already comes as `name@host` (also `RELEASE_DISTRIBUTION`
is then set to `name`) - the binary must not append a host of its own in that case. This is for
a language with no BEAM node of its own: setting it for elixir, erlang or gleam is refused when
the YAML loads, since those already get `RELEASE_COOKIE`/`RELEASE_NODE` unconditionally.

With `non_beam_distribution_env: true` set, the Applications page shows the same "OTP
connected"/"OTP not connected" indicator next to the instance a BEAM application gets, using a
plain `Node.connect/1` - nothing calls into the process over RPC, since it has no OTP
application to answer one. This is a connectivity check only: it says whether DeployEx itself
can still reach the node by the name and cookie it handed the process, not whether the process
went on to join any other node's cluster, which is entirely between the process and that other
node.

> [!ATTENTION]
> A node that forces TLS distribution (`-proto_dist inet_tls`, see "Enhancing OTP Distribution
> Security with mTLS" in [Elixir Application - No Ecto](../local-elixir/README.md)) cannot be
> joined by a `non_beam_distribution_env: true` process that only speaks plain-TCP distribution.
> DeployEx's own node does this by default in a built release (Docker, and the AWS/GCP/Azure
> installers) - not when run from source, as in this guide. Two ways out, both with a real cost:
>
> 1. Make the non-BEAM process speak TLS distribution too. `erl_dist` and the other crates
>    implementing the Erlang distribution protocol speak plain-TCP, with no TLS handshake, so
>    whoever writes or picks the crate has to add it: wrap the TCP stream in mutual TLS, using
>    the same certificate, key and CA DeployEx itself is configured with
>    (`DEPLOYEX_OTP_TLS_CERT_PATH`, or the cert/key/CA files named in `inet_tls.conf`), and
>    verify the peer against that same CA. One detail `inet_tls_dist` does differently from
>    plain-TCP distribution: its socket stays in `{packet, 4}` mode (a 4-byte length prefix) for
>    the whole connection, handshake messages included, while `inet_tcp_dist`'s listening socket
>    starts in `{packet, 2}` and only switches to `{packet, 4}` once the handshake has already
>    finished (`dist_util:connection/1`'s `f_setopts_pre_nodeup`). A crate's handshake code
>    written against plain-TCP framing expects the 2-byte prefix throughout, so running it over
>    TLS needs a small translation layer on the handshake messages specifically, not just a
>    TLS-wrapped socket - the message channel used after the handshake already reads and writes
>    a 4-byte prefix on both transports and needs no such translation.
>    [`erl_dist_tls`](https://github.com/deployex/rust-elixir-cluster/tree/main/rust_agent/erl_dist_tls)
>    is a working implementation of this translation layer for `erl_dist`, shared by the two
>    agents in the [rust-elixir-cluster](https://github.com/deployex/rust-elixir-cluster) demo -
>    see its own "Mutual TLS" section for how to point either agent at the same certificate, key
>    and CA a DeployEx deployment generates.
> 2. Disable mTLS for the whole deployment, not just this one connection: set
>    `DEPLOYEX_OTP_TLS_ENABLED=false` (Docker, or an `otp_tls_enabled: false` key in the
>    AWS/GCP/Azure installer's YAML config - see the env var reference in
>    [README.md](../../../README.md)). Every monitored BEAM app's own `env.sh` follows
>    DeployEx's lead automatically (each turns TLS distribution on only when it finds the
>    certificate file DeployEx's boot would otherwise have written), so this one change is
>    enough for the whole deployment - and that is exactly its cost: every BEAM-to-BEAM
>    distribution connection in that deployment loses TLS too, not only the non-BEAM one this
>    was done for.

> [!ATTENTION]
> This check's `Node.connect/1` makes DeployEx's own node a peer of the process, alongside
> whatever else connects to it (an orchestrator application, for instance). A process that
> assumes only one peer ever connects - sharing a single outgoing-message channel across every
> connection instead of giving each its own - can misroute a reply: another connection's task
> can win the race to dequeue it and send it out on the wrong socket, which the receiving node
> then silently drops, since plain `send` has no multi-hop routing. The caller sees this as a
> timeout, with nothing on the process side to explain why. Give every connection its own
> outgoing channel, and route each reply through the connection that sent the request.
