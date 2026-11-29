# Oban

An application that runs background jobs with [Oban](https://hexdocs.pm/oban) can have them in the dashboard of DeployEx. The
**Oban** page lists the applications that are set up for it, and opens [Oban Web](https://hexdocs.pm/oban_web) for the one you
pick: the jobs by state, the queues, and the nodes that run them.

![Picking an application on the Oban page and its jobs](../../static/oban.gif)

DeployEx does not ask the node of the application for the jobs. They are rows in its database, and what the page does to a
queue or to a running job travels through that database too. That has three consequences:

- The page works while the application restarts, is being deployed, or is down.
- Any DeployEx that reaches the database shows the same jobs. With one DeployEx on each host or in each pod, it does not
  matter which one answers.
- DeployEx needs a connection to the database, and nothing else from the application.

## Turn it on

Add an `oban` section to the application in the YAML. `oban: {}` takes every default:

```yaml
applications:
  - name: "myphoenixapp"
    env:
      - key: DATABASE_URL
        value: "ecto://user:password@db.example.com/myphoenixapp"
    oban: {}
```

The **Oban** item appears in the sidebar when at least one application has the section. The section is read when DeployEx
starts.

| Field | Default | What it is |
|---|---|---|
| `database_url_env` | `DATABASE_URL` | The environment variable that holds the address of the database |
| `ssl` | `false` | Connect with TLS and check the certificate of the database |
| `cacertfile` | the CAs of the system | With `ssl`, the CA the certificate is checked against |
| `pool_size` | `2` | Connections DeployEx keeps open, plus one to listen for notifications |
| `prefix` | `public` | The schema of the Oban tables, when the application sets a `prefix` for Oban |

A database that asks for TLS with its own CA, such as Amazon RDS:

```yaml
    oban:
      ssl: true
      cacertfile: "/app/global-bundle.pem"
```

### Where the address comes from

The address of the database is never written in the `oban` section. DeployEx reads the variable named by `database_url_env`
where the application gets it from, in this order:

1. The `secrets` of the application.
2. The `env` of the application.
3. The environment DeployEx itself runs with, which the application inherits.

So an application that already gets `DATABASE_URL` needs nothing more than `oban: {}`.

DeployEx connects the first time the page of the application is opened, not when it starts. An application nobody looks at
costs no connection, and a database that is away never keeps DeployEx from starting.

## What a user can do

| Role | On the Oban page |
|---|---|
| Admin | Everything Oban Web offers: pause, resume and scale a queue, cancel, retry, edit and delete a job |
| Read-only | Sees the jobs, with their arguments, and the queues. Changes nothing |

DeployEx connects with the database user of the application, so what an admin does here is not checked by the application.
Each change is written to the log of DeployEx with the user and the application:

```
Oban Web: ana@example.com did cancel_jobs on myphoenixapp
```

## What DeployEx does not do

DeployEx starts an Oban instance of its own for each application, for Oban Web to read and act through. It only looks:

- **It never runs a job.** It has no queue. When the application starts a queue on every node with `Oban.start_queue/2`,
  DeployEx hears that too: the queue it gets fetches nothing and is stopped within a second.
- **It is never the leader.** The leader runs the cron, the pruner and the lifeline of the application. DeployEx has none of
  them and does not take part in the election.
- **It stages nothing and prunes nothing.**

## What the application needs

- **Postgres.** The page reads the Oban tables of a Postgres database.
- **The Postgres notifier**, which is the default of Oban. With `Oban.Notifiers.PG`, what the page does never reaches the
  application, since DeployEx is not in its cluster.
- **`oban_met`**, for the queues page, the counters and the chart. It comes with `oban_web`, so an application that mounts
  Oban Web already has it. Without it the jobs are still listed, and the page says that no node reports its queues.
- **An Oban that DeployEx can read.** DeployEx is built with Oban 2.24 and Oban Web 2.13.
- **A direct connection.** A connection pooler in transaction mode, such as PgBouncer, does not carry notifications. Point
  `database_url_env` at a variable with the direct address.

## When something is wrong

| The page says | What to check |
|---|---|
| `DATABASE_URL is not in the secrets of myapp, in its env, or in the environment` | The name in `database_url_env`, and where the application gets the variable from |
| `The database does not answer` | The address, the network between DeployEx and the database, and `ssl` |
| `The database has no Oban tables in the schema "public"` | The `prefix`, and that the application has run the Oban migrations |
| `No node reports its queues` | `oban_met` in the application, its notifier, and a pooler between DeployEx and the database |

In the first three cases DeployEx closes its connections again, and opens them the next time the page is opened.

Right after the page is opened, Oban Web can show **Disconnected** or **Solitary** for a few seconds, until the nodes of the
application have reported.
