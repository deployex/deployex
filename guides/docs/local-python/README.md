## 1. Running DeployEx and Monitored Python Application locally

For local testing, the root path used for distribution releases and versions is `/tmp/deployex/bucket`. Let's create the required release folders:
```bash
export monitored_app_name=mypythonapp
mkdir -p /tmp/deployex/bucket/dist/${monitored_app_name}
mkdir -p /tmp/deployex/bucket/versions/${monitored_app_name}/local/
```

It is important to note that for local deployments, DeployEx will use the path `/tmp/deployex/varlib` for local storage. This means you can delete the entire folder to reset any local version, history, or configurations.

## 2. Creating a Python app (default name is `mypythonapp`)

Python ships no release to boot and joins no OTP distribution, so DeployEx runs `bin/mypythonapp` itself under `python3 -u`, see [Foundation.Language.Python](../../../apps/foundation/lib/foundation/language/python.ex). `-u` is there so stdout reaches the log file and the dashboard's Logs page as the application writes it, not buffered behind a pipe the way Python defaults to.

```bash
mkdir -p mypythonapp/bin
cd mypythonapp
```

Create `bin/mypythonapp` - this file is the release's entry point, and must be executable:
```python
#!/usr/bin/env python3
import http.server
import os

PORT = int(os.environ["PORT"])


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok\n")
        else:
            self.send_response(404)
            self.end_headers()


print(f"mypythonapp listening on :{PORT}", flush=True)
http.server.HTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
```

```bash
chmod +x bin/mypythonapp
```

> [!ATTENTION]
> `PORT` is the environment variable DeployEx exports for the key named in `replica_ports` below - see "Adding a Python Monitored Application". An application that reads a different variable name needs that name in `replica_ports` instead.

## 3. Generate a release

A Python release is `bin/<app_name>` at the root of the release, plus a `venv` directory there with any packages it needs - DeployEx runs `venv/bin/python3` when it is there and the `python3` of the host otherwise, see [Foundation.Language.Python](../../../apps/foundation/lib/foundation/language/python.ex). This example has no dependency outside the standard library, so there is no `venv` to build:

```bash
export app_name=mypythonapp
tar -czf ${app_name}-0.1.0.tar.gz bin
cp ${app_name}-0.1.0.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.0\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

> [!NOTE]
> An application with dependencies ships them as a `venv` next to `bin/`: build it with `python3 -m venv venv && venv/bin/pip install -r requirements.txt` before packing the tarball, so `venv` is included alongside `bin/mypythonapp`. The two versions of an application can then need different packages, the same as two releases of any other language.

## 4. Running DeployEx and deploy the app

### Adding a Python Monitored Application

The default `dev` application for deployex is `myphoenixapp`. To add a Python application to monitoring, update the `config/dev.exs` file:

```elixir
config :foundation,
  env: "local",
  var_path: "/tmp/deployex/varlib",
  monitored_app_log_path: "/tmp/deployex/varlog",
  applications: [
    %{
      name: "mypythonapp",
      replicas: 1,
      language: "python",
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
> Unlike the YAML file a release reads in production - where every one of these has a default, see [YAML Configuration](../yaml/README.md) - a raw map here gets none of them. `deploy_rollback_timeout_ms` and `deploy_schedule_interval_ms` default to `0` when missing, which ghosts the deploy before it ever has a chance to come up; `monitoring` and `certificates` are read directly off the map with no default either, and their absence crashes the GenServer that reads the application list. All four are required here even though none of them says anything Python-specific.

### Running DeployEx

> [!ATTENTION]
> The file `config/dev.exs` contains defaults for local development. Note that these configurations only apply to development environments; production environments require configuration via YAML file.

Move back to the DeployEx project and run the command line:

```bash
iex --sname deployex --cookie cookie -S mix phx.server
...
[info] Full deploy instance: 1 sname: mypythonapp-7510ir
[info] Initializing monitor server for sname: mypythonapp-7510ir language: python
[info] Ensure running requested for sname: mypythonapp-7510ir version: 0.1.0
[info]  # Identified executable: /tmp/deployex/varlib/service/mypythonapp/mypythonapp-7510ir/current/bin/mypythonapp
[info]  # Starting application
[info]  # Running sname: mypythonapp-7510ir, monitoring pid = #PID<0.2355.0>, OS process = 48339 sname: mypythonapp-7510ir
...
iex(deployex@hostname)1>
```

You should then see it respond on the port you gave it:
```bash
curl localhost:4001/health
ok
```

Visit [localhost:5001](http://localhost:5001/) and open the application: since a Python process never joins OTP distribution, the instance shows as a plain OS process, with no node name and no mTLS status - there is no node to report either over. Leave this terminal running and open a new one to build and release a new version of the app.

## 5. Updating the application

Python has no hot-upgrade mechanism - see `hot_upgrade_supported?/0` in the adapter - so every update is a full deployment: the running instance is terminated and the new one takes its place. Keep DeployEx running in another terminal, edit `bin/mypythonapp` and publish the next version:

```bash
export app_name=mypythonapp
tar -czf ${app_name}-0.1.1.tar.gz bin
cp ${app_name}-0.1.1.tar.gz /tmp/deployex/bucket/dist/${app_name}/
echo "{\"version\":\"0.1.1\",\"pre_commands\": [],\"hash\":\"local\"}" | jq > /tmp/deployex/bucket/versions/${app_name}/local/current.json
```

DeployEx picks it up on its next `deploy_schedule_interval_ms` tick and replaces the running instance.

## 6. Readiness and liveness over HTTP

A Python process has no OTP node for DeployEx to ask about its boot status, so `otp` readiness and liveness are refused when the YAML loads - see [Foundation.Language.Python](../../../apps/foundation/lib/foundation/language/python.ex). With no `readiness` section at all, as above, DeployEx uses `timeout`: the instance counts as ready once it has stayed up for `min_ready_ms`, whether or not it is actually serving anything.

> [!ATTENTION]
> `readiness: "http"` and `liveness: "http"` cannot be set from `config/dev.exs` the way the rest of this app's config is: they need a real `%Foundation.Yaml.Readiness{}`/`%Foundation.Yaml.Liveness{}` struct, which `config/dev.exs` cannot build - it is loaded before `foundation` itself is compiled, so the struct's module is not there yet. A production release gets these from the YAML file instead, parsed at runtime after DeployEx has booted, long after that ordering problem is gone - see the `readiness`/`liveness` section of [YAML Configuration](../yaml/README.md). `config/dev.exs` stays on the `timeout` default for every non-Elixir language for this reason.
