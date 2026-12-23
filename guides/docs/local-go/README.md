## 1. Running DeployEx and Monitored Go Application locally

For local testing, the root path used for distribution releases and versions is `/tmp/deployex/bucket`. Let's create the required release folders:
```bash
export monitored_app_name=mygoapp
mkdir -p /tmp/deployex/bucket/dist/${monitored_app_name}
mkdir -p /tmp/deployex/bucket/versions/${monitored_app_name}/local/
```

It is important to note that for local deployments, DeployEx will use the path `/tmp/deployex/varlib` for local storage. This means you can delete the entire folder to reset any local version, history, or configurations.

## 2. Creating a Go app (default name is `mygoapp`)

A Go release is a single statically linked binary - there is no separate interpreter or VM to find at run time, see [Foundation.Language.Go](../../../apps/foundation/lib/foundation/language/go.ex). DeployEx execs it directly as `bin/mygoapp` from the root of the release, so that is the one file a release has to produce.

```bash
mkdir mygoapp && cd mygoapp
go mod init mygoapp
```

Add a `main.go` that listens on the port DeployEx assigns it and answers a health check:
```go
package main

import (
	"fmt"
	"log"
	"net/http"
	"os"
)

func main() {
	port := os.Getenv("PORT")
	http.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, "ok")
	})
	log.Printf("mygoapp listening on :%s", port)
	log.Fatal(http.ListenAndServe(":"+port, nil))
}
```

> [!ATTENTION]
> `PORT` is the environment variable DeployEx exports for the key named in `replica_ports` below - see "Adding a Go Monitored Application". An application that reads a different variable name needs that name in `replica_ports` instead.

## 3. Generate a release

A Go release is the binary itself, built for the OS and architecture DeployEx runs on, placed at `bin/<app_name>` in an otherwise empty release root:
```bash
mkdir -p bin
go build -o bin/mygoapp .
```

Pack the release and move it to the distributed folder, then publish the version:
```bash
export app_name=mygoapp
tar -czf ${app_name}-0.1.0.tar.gz bin
cp ${app_name}-0.1.0.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.0\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

## 4. Running DeployEx and deploy the app

### Adding a Go Monitored Application

The default `dev` application for deployex is `myphoenixapp`. To add a Go application to monitoring, update the `config/dev.exs` file:

```elixir
config :foundation,
  env: "local",
  var_path: "/tmp/deployex/varlib",
  monitored_app_log_path: "/tmp/deployex/varlog",
  applications: [
    %{
      name: "mygoapp",
      replicas: 1,
      language: "go",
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
> Unlike the YAML file a release reads in production - where every one of these has a default, see [YAML Configuration](../yaml/README.md) - a raw map here gets none of them. `deploy_rollback_timeout_ms` and `deploy_schedule_interval_ms` default to `0` when missing, which ghosts the deploy before it ever has a chance to come up; `monitoring` and `certificates` are read directly off the map with no default either, and their absence crashes the GenServer that reads the application list. All four are required here even though none of them says anything Go-specific.

### Running DeployEx

> [!ATTENTION]
> The file `config/dev.exs` contains defaults for local development. Note that these configurations only apply to development environments; production environments require configuration via YAML file.

Move back to the DeployEx project and run the command line:

```bash
iex --sname deployex --cookie cookie -S mix phx.server
...
[info] Full deploy instance: 1 sname: mygoapp-cubusx
[info] Initializing monitor server for sname: mygoapp-cubusx language: go
[info] Ensure running requested for sname: mygoapp-cubusx version: 0.1.0
[info]  # Identified executable: /tmp/deployex/varlib/service/mygoapp/mygoapp-cubusx/current/bin/mygoapp
[info]  # Starting application
[info]  # Running sname: mygoapp-cubusx, monitoring pid = #PID<0.2364.0>, OS process = 48348 sname: mygoapp-cubusx
...
iex(deployex@hostname)1>
```

You should then see it respond on the port you gave it:
```bash
curl localhost:4001/health
ok
```

Visit [localhost:5001](http://localhost:5001/) and open the application: since a Go process never joins OTP distribution, the instance shows as a plain OS process, with no node name and no mTLS status - there is no node to report either over. Leave this terminal running and open a new one to build and release a new version of the app.

## 5. Updating the application

A Go app has no hot-upgrade mechanism - see `hot_upgrade_supported?/0` in the adapter - so every update is a full deployment: the running instance is terminated and the new one takes its place. Keep DeployEx running in another terminal, rebuild the binary and publish the next version:

```bash
export app_name=mygoapp
go build -o bin/${app_name} .
tar -czf ${app_name}-0.1.1.tar.gz bin
cp ${app_name}-0.1.1.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.1\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

DeployEx picks it up on its next `deploy_schedule_interval_ms` tick and replaces the running instance.

## 6. Readiness and liveness over HTTP

A Go process has no OTP node for DeployEx to ask about its boot status, so `otp` readiness and liveness are refused when the YAML loads - see [Foundation.Language.Go](../../../apps/foundation/lib/foundation/language/go.ex). With no `readiness` section at all, as above, DeployEx uses `timeout`: the instance counts as ready once it has stayed up for `min_ready_ms`, whether or not it is actually serving anything.

> [!ATTENTION]
> `readiness: "http"` and `liveness: "http"` cannot be set from `config/dev.exs` the way the rest of this app's config is: they need a real `%Foundation.Yaml.Readiness{}`/`%Foundation.Yaml.Liveness{}` struct, which `config/dev.exs` cannot build - it is loaded before `foundation` itself is compiled, so the struct's module is not there yet. A production release gets these from the YAML file instead, parsed at runtime after DeployEx has booted, long after that ordering problem is gone - see the `readiness`/`liveness` section of [YAML Configuration](../yaml/README.md). `config/dev.exs` stays on the `timeout` default for every non-Elixir language for this reason.
