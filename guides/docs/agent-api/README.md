# Agent API

DeployEx can serve a JSON API and an event stream on a port of its own. Scripts, CI pipelines and other tools use it to read
the state of the host and the logs of its apps without the dashboard, and to restart an app, clear its ghosted versions or set
its mode. It is off by default.

The HTTP resources below are also described as an [OpenAPI document](openapi.yaml), for a generated client or an agent that
reads the API from its schema instead of this guide.

The [agent-api-mcp](https://github.com/deployex/agent-api-mcp) server wraps every resource below one-to-one as an MCP tool,
plus `check_rollout`, which polls every configured host the way a deploy pipeline would (see
["Check a rollout from a pipeline"](#check-a-rollout-from-a-pipeline)). An MCP client points at it with the same token as any
other caller.

## Turn it on

1. Make a token and its entry:

   ```bash
   TOKEN=$(openssl rand -hex 32)
   echo "ci:read:$(printf %s "$TOKEN" | sha256sum | cut -d' ' -f1)"
   ```

   Give the token to the client. DeployEx keeps only the SHA-256 hash.

2. Put the entry in the `DEPLOYEX_API_TOKENS` secret, next to `DEPLOYEX_SECRET_KEY_BASE` (aws, gcp or env secrets adapter).
   Separate the entries with commas:

   ```text
   ci:read:9f86d081...,ops:read+operate:2c26b46b...
   ```

   Each entry is `name:scopes:sha256`. Join the scopes with `+`. The scopes are `read`, `operate` (see [Operate](#operate)) and
   `inspect` (see [Observer Web](#observer-web)).
   `operate` does not include `read`, so a token that reads and operates lists `read+operate`. DeployEx ignores an entry that
   it cannot parse, and logs its position, not its value.

3. Turn the listener on in the YAML file:

   ```yaml
   agent_api:
     enabled: true                                        # Optional, default: false
     port: 5002                                           # Optional, default: 5002
   ```

   To serve only HTTPS, add a certificate and its key. Both files must exist when DeployEx starts, or the boot stops with
   `agent_api certfile <path> not found`:

   ```yaml
     certfile: "/etc/deployex/api.crt"
     keyfile: "/etc/deployex/api.key"
   ```

4. Restart DeployEx. It reads the section and the secret when it starts.

To rotate a token, add the new entry, move the client to the new token, then remove the old entry. Restart DeployEx after
each change of the secret.

Keep the port off public load balancers. Allow it only from the hosts that call it, for example with a security group rule.
Set `certfile` and `keyfile` when the traffic leaves the private network. The HTTP resources and the `apps` topic never
return the app env, a secret or the pre_commands of a version. The one exception is a token with the `inspect` scope under
`/v1/observer`, which reads what a process holds (see [Observer Web](#observer-web)). The `events` topic sends the payloads that the webhook adapter
gets. The logs are what the apps write to stdout and stderr, so a `read` token sees all that an app logs.

## HTTP

Send the token in the `Authorization` header:

```bash
curl -H "Authorization: Bearer $TOKEN" http://10.0.1.12:5002/v1/apps/myphoenixapp
```

| Path | Returns |
|---|---|
| `GET /v1/node` | DeployEx: the node, version, `started_at` (the start of its VM), OTP and Elixir versions. The host: the OS, `uptime_seconds`, CPU and memory |
| `GET /v1/node/versions` | The hot upgrades DeployEx applied to itself, each with the `from_version` it started from. A full installation is not recorded |
| `GET /v1/node/relups/:from_version/:to_version` | The relup DeployEx kept for a hot upgrade of itself, in the shape of the one of an app below. `404` when none was kept |
| `GET /v1/node/appups/:from_version/:to_version` | The appups DeployEx kept for a hot upgrade of itself, in the shape of the ones of an app below. `404` when none was kept |
| `GET /v1/apps` | Every monitored app, as below |
| `GET /v1/apps/:name` | One monitored app: its mode, its ghosted versions and its instances |
| `GET /v1/apps/:name/versions` | The version history of the app. Each version has `hot_upgrade_config_change`, what its release asked for in `current.json`: `true`, `false`, or `null` when it did not say, and `from_version`, the version a hot upgrade started from, `null` for a full deployment |
| `GET /v1/apps/:name/relups/:from_version/:to_version` | The relup DeployEx kept for a hot upgrade between two versions: the `steps` the node ran in order, each with its `meaning`, a `summary` of what it does, the script in `relup`, and in `version_update` what the instruction that moves the version on traces and logs did on the node (`traces`, `traces_found`, `logs`), `null` when the relup has none, in `protocols` the consolidated protocols it loaded (`reloaded`, `failed`, `consolidated`), and in `pipelines` the Broadway pipelines it stopped and started again (`name`, `stopped`, `started`), and in `jobs` the Oban queues it paused (`name`, `queues`, `running`, `resumed`). `404` when none was kept |
| `GET /v1/apps/:name/appups/:from_version/:to_version` | The appups DeployEx kept for a hot upgrade between two versions: in `apps`, one entry for every OTP application the upgrade replaced the code of, the app and the dependencies that changed, with its new `vsn`, the `appup` script as it was on disk right before the upgrade, and in `jellyfish` what Jellyfish recorded when it wrote the script (`name`, `type`, `from`, `to`, and the file itself in `raw`). An application whose appup or `jellyfish.json` could not be read is left out. `404` when none was kept, which is also the answer for an upgrade that replaced the code of no application |
| `GET /v1/apps/:name/ghosted` | The ghosted versions of the app |
| `GET /v1/apps/:name/logs` | The stdout or stderr lines of one instance of the app (see [Logs](#logs)) |

```json
{
  "name": "myphoenixapp",
  "language": "elixir",
  "replicas": 2,
  "mode": "automatic",
  "manual_version": null,
  "ghosted_versions": ["1.4.1"],
  "instances": [
    {
      "sname": "myphoenixapp-kxp3wq",
      "node": "myphoenixapp-kxp3wq@ip-10-0-1-12",
      "version": "1.4.2",
      "status": "running",
      "otp": "connected",
      "last_deployment": "hot_upgrade",
      "crash_restart_count": 0,
      "force_restart_count": 0,
      "started_at": "2026-10-23T09:12:45Z",
      "ports": [{"key": "PORT", "port": 4000}]
    }
  ]
}
```

Times are UTC, in ISO 8601. `started_at` is when the instance last started, and it is `null` for an instance that did not start.

| Status | When |
|---|---|
| `401` | No token, or a token that is not in `DEPLOYEX_API_TOKENS` |
| `403` | The token does not have the scope of the path |
| `404` | The host does not monitor the app, or the path does not exist |
| `503` | DeployEx did not answer, for example while it starts |

## Operate

A token with the `operate` scope can do what the dashboard buttons do. Each call first checks that the host monitors the app
named in the path. The restart is the Full Restart: the monitored app is down until its first instance is back.

| Call | Does | Returns |
|---|---|---|
| `POST /v1/apps/:name/restart` | Stops every instance at once and deploys each again, as Full Restart | `202`. It runs after the reply |
| `DELETE /v1/apps/:name/ghosted/:version` | Removes one ghosted version | `200` with the rest. `404` if it is not ghosted |
| `POST /v1/apps/:name/ghosted/clear` | Clears the ghosted versions | `200` with an empty list |
| `PUT /v1/apps/:name/mode` | Sets the mode | `200`. `422` for an unknown mode or a version not in the history. `400` for bad JSON |

The mode call takes a JSON body, `{"mode": "automatic"}` or `{"mode": "manual", "version": "1.4.1"}`:

```bash
curl -X PUT -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d '{"mode": "manual", "version": "1.4.1"}' http://10.0.1.12:5002/v1/apps/myphoenixapp/mode
```

`GET /v1/apps/:name` shows a new mode within about one second, at the next status refresh. A `503` from the mode call can still
set the mode later, so read `GET /v1/apps/:name` before a retry.

Each operate call with a known token writes one audit line to the DeployEx log, also when DeployEx refuses the call
(`404`, `422`, `503`) or the token has no `operate` scope:

```text
Agent API operate: token=ops from=10.0.1.20 action=set_mode app="myphoenixapp" mode="manual" version="1.4.1" result=ok
Agent API operate: token=ci from=10.0.1.20 action="POST /v1/apps/myphoenixapp/restart" result=forbidden
```

A call with the `operate` scope that DeployEx cannot read gets no audit line: `400` for a body that is not JSON, `413` for
a body over 4 KB, and `406` for an `Accept` header without JSON.

## Observer Web

The [JSON API of Observer Web](https://github.com/deployex/observer_web/blob/main/guides/openapi.yaml) is served under
`/v1/observer`, for DeployEx itself and every monitored app it is connected to: the processes of a node, its ETS and Mnesia
tables, its network, logs, metrics, running applications and their supervision trees, the crash dumps under `var_path`, and
a bounded trace of one function. Each resource is described in that document; `GET /v1/observer` lists the nodes.

```bash
curl -H "Authorization: Bearer $TOKEN" http://10.0.1.12:5002/v1/observer/processes?node=myphoenixapp-kxp3wq@ip-10-0-1-12
```

Every path needs the `read` scope. The other scopes of the token decide what it may do there:

| Scope | Adds |
|---|---|
| `read` | Every `GET`: the shape of a node, never what a process holds |
| `operate` | What puts work on a node: `POST /v1/observer/trace`, and loading a crash dump |
| `inspect` | What shows the data a process holds: the arguments of a traced call (`tool=display`), and the state, messages and stack of a process in a crash dump |

Give `inspect` only to a client that would be allowed a remote console on the node. Process state, the arguments of a call and
a crash dump can hold credentials, tokens and the data of users. A token that traces with arguments lists
`read+operate+inspect`.

The [observer-web-mcp](https://github.com/deployex/observer-web-mcp) server turns these resources into MCP tools. Point it
at the mount with the token:

```json
{
  "env": {
    "OBSERVER_WEB_API_URL": "http://10.0.1.12:5002/v1/observer",
    "OBSERVER_WEB_API_AUTH_HEADER": "Bearer <token>"
  }
}
```

A trace and the load of a crash dump are not written to the audit log of [Operate](#operate).

## Event stream

The socket is a Phoenix Channels socket at `/v1/socket`. Send the token as the Phoenix `authToken`, never in the URL:

```js
import {Socket} from "phoenix"

const socket = new Socket("ws://10.0.1.12:5002/v1/socket", {authToken: token})
socket.connect()

const channel = socket.channel("events")
channel.on("event", ({event, payload}) => console.log(event, payload))
channel.join()
```

The socket refuses a browser page from another site, so run the client outside a browser, for example in Node or a CI job.

A client without the Phoenix JavaScript library sends the token in the `Sec-WebSocket-Protocol` header of the upgrade, as
`phoenix, base64url.bearer.phx.<the token in base64, without padding>`, and connects to `/v1/socket/websocket?vsn=2.0.0`.
It sends a `heartbeat` on the `phoenix` topic at least every 60 seconds, or DeployEx closes the socket.

| Topic | Pushes |
|---|---|
| `events` | `event` for each notification event, with the body that the webhook adapter posts: `event`, `timestamp`, `payload` |
| `apps` | The join reply has `apps`, every app as in `GET /v1/apps`. Then `app` each time one app changes |
| `logs:<sname>:<type>` | `logs` with the new lines of one instance, as the `logs` list of `GET /v1/apps/:name/logs` (see [Logs](#logs)) |

The `apps` topic also pushes `app_removed`, with the `name` of an app that the host no longer monitors. The events have the
names and payloads that the `Foundation.Notifications` module documents. The `events` topic sends only the events
of this host, also when DeployEx nodes are connected.

## Logs

DeployEx keeps the stdout and stderr lines of each instance in memory for `logs_retention_time_ms` (1 hour by default). A
restart of DeployEx clears them. A `read` token gets them by the `sname` of the instance and the log type:

```bash
curl -H "Authorization: Bearer $TOKEN" \
  "http://10.0.1.12:5002/v1/apps/myphoenixapp/logs?sname=myphoenixapp-kxp3wq&type=stdout&since=2026-10-23T09:12:00Z"
```

```json
{
  "logs": [
    {"timestamp": "2026-10-23T09:12:45.120Z", "line": "09:12:45.118 [info] Running MyphoenixappWeb.Endpoint with Bandit"},
    {"timestamp": "2026-10-23T09:12:45.120Z", "line": "09:12:45.119 [info] Access MyphoenixappWeb.Endpoint at http://localhost:4000"}
  ],
  "truncated": false
}
```

| Parameter | Value |
|---|---|
| `sname` | Required. An instance in `GET /v1/apps/:name`, or an old one: each version in `/versions` and `/ghosted` has its `sname` |
| `type` | Required. `stdout` or `stderr` |
| `since` | Optional. An ISO 8601 time with an offset. Returns the lines at or after it. Without it, the lines that DeployEx keeps |
| `limit` | Optional. The maximum number of lines to return, from 1 to 10000. The default is 1000 |

The lines come oldest first. `timestamp` is the time DeployEx read the line, to the millisecond. A long line that `tail` sends
in two parts comes as two entries. In a URL, write the `+` of an offset as `%2B`, or use `Z`. To poll, send the last
`timestamp` as `since` on each call, and drop the lines with that time that you already have.

When more lines match than `limit`, DeployEx returns the newest ones and sets `truncated` to `true`. A poll counts the lines
at `since` again, so a poll with `truncated` set can have missed older lines. Poll more often, or join the `logs` topic.

| Status | When |
|---|---|
| `404` | The `sname` is not an instance of the app, or DeployEx keeps no logs for it |
| `422` | No `sname`, a `type` that is not `stdout` or `stderr`, a `since` that is not ISO 8601 with an offset, or an invalid `limit` |

The `logs:<sname>:<type>` topic pushes `logs` with each new group of lines:

```js
const channel = socket.channel("logs:myphoenixapp-kxp3wq:stderr")
channel.on("logs", ({logs}) => logs.forEach(({timestamp, line}) => console.log(timestamp, line)))
channel.join()
```

The join fails with `not_found` for an `sname` or a `type` that the `GET` refuses with `404` or `422`, with `forbidden` for a
token without `read`, and with `unavailable` before the first status update, so join again later. To miss no line, join the
topic before the `GET`, and drop the lines that come in both.

## Check a rollout from a pipeline

After the pipeline writes a new `current.json`, it can ask each host whether the version runs or is ghosted. Each host answers
for itself only: with several DeployEx connected, a pod ghosts a bad version on its own, and checking one host says nothing
about the others. `$HOSTS` below is every host of the fleet, not one of them:

```bash
for host in $HOSTS; do
  app=$(curl -sf -H "Authorization: Bearer $TOKEN" "http://$host:5002/v1/apps/myphoenixapp")

  if echo "$app" | jq -e --arg v "$VERSION" '.ghosted_versions | index($v) != null' > /dev/null; then
    echo "ghosted on $host"
    exit 1
  fi

  echo "$app" | jq -e --arg v "$VERSION" \
    '(.instances | length) == .replicas and all(.instances[]; .version == $v and .status == "running")' > /dev/null ||
    { echo "not yet running on $host"; exit 1; }
done
echo "running on every host"
```

None of this is urgent for the application itself: DeployEx never stops the previous version until the new one passes its
readiness check (see [Application Readiness](../yaml/README.md#application-readiness) and `deploy_rollback_timeout_ms`), so a
version that gets ghosted was never serving anything to begin with. When the version is ghosted, the pipeline writes the
previous version back to `current.json` - not to protect the application, which was never at risk, but so a new or restarted
host does not spend its own `deploy_rollback_timeout_ms` discovering the same bad version all over again.

For an application with a `release_public_key`, the pipeline signs the previous version again, it does not put the old
`current.json` and its signature back: those are a replay, and are refused. See
[Signing monitored-app releases](../yaml/README.md#signing-monitored-app-releases).

[`rollout-guard`](https://github.com/deployex/rollout-guard) is this as a GitHub Action: it polls every host, fails fast on a ghosted
version, an unauthorized token, or an app not monitored on a host, and otherwise keeps waiting up to a timeout, rather than on a
single check against a single host.

## Local run

Export the tokens before you start DeployEx. The listener then serves `http://localhost:5002`:

```bash
export DEPLOYEX_API_TOKENS="dev:read:$(printf %s "$TOKEN" | shasum -a 256 | cut -d' ' -f1)"
make start
```
