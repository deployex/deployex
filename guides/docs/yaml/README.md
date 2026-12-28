# YAML Configuration and Management

## Overview

The YAML configuration file serves as the central configuration for DeployEx, controlling both installation and runtime behavior. DeployEx fetches this configuration from the path specified in `DEPLOYEX_CONFIG_YAML_PATH`.

## Installation

DeployEx can be installed directly on **Ubuntu 24.04/Debian** servers using the [deployex script](/devops/installer/deployex.sh) included in the release package. This script supports multiple operations using the same YAML configuration file:

```bash
Usage:
  ./deployex.sh --install [config_file] [--dist <base_url>]
  ./deployex.sh --update [config_file] [--dist <base_url>]
  ./deployex.sh --uninstall [config_file]
  ./deployex.sh --hot-upgrade <release_path> [config_file]
  ./deployex.sh --help
```

**Installation Commands:**
- `--install` - Initial DeployEx installation
- `--update` - Update existing DeployEx installation
- `--uninstall` - Remove DeployEx installation
- `--hot-upgrade` - Apply hot-upgrade to running DeployEx instance

For installation examples, see:
- [Calori Web Server - AWS Setup](https://github.com/thiagoesteves/calori/blob/main/devops/aws/terraform/modules/standard-account/cloud-config.tpl)
- [Calori Web Server - GCP Setup](https://github.com/thiagoesteves/calori/blob/main/devops/gcp/terraform/modules/standard-account/cloud-config.tpl)
- [Example YAML Configuration](/devops/installer/deployex-aws.yaml)

## Configuration Structure

```yaml
# ============================================================================
# DEPLOYEX CONFIGURATION
# ============================================================================

account_name: "prod"                                     # Cloud/Environment Account name
hostname: "deployex.myphoenixapp.com"                    # Deployex hostname
port: 5001                                               # Deployex port
scheme: "https"                                          # Public URL scheme: https (port 443) or http (port 80) (optional)
check_origin: ["//deployex.myphoenixapp.com"]           # Endpoint origin check: list of allowed origins, or false (optional)

# Release Distribution
release_adapter: "s3"                                    # Release adapter: s3, gcp-storage, azure-storage or local
release_bucket: "myphoenixapp-prod-distribution"         # Release distribution bucket name (the container name for azure-storage)

# Secrets Management
secrets_adapter: "aws"                                   # Secrets adapter: aws, gcp, env, directory, 1password-connect or 1password-cli
secrets_path: "deployex-myphoenixapp-prod-secrets"       # Secret path to retrieve from

# Cloud Provider Configuration
aws_region: "sa-east-1"                                  # AWS region (only for AWS)
google_credentials: "/home/ubuntu/gcp-config.json"       # Google credentials (only for GCP)
azure_storage_account: "myphoenixappstorage"             # Storage account name (only for Azure)
azure_storage_account_key_path: "/home/ubuntu/azure-storage-account-key" # Path to a file holding the storage account key (only for Azure)

# System Configuration
version: "1.2.1"                                         # DeployEx version
otp_version: 28                                          # OTP version (must match monitored apps)
os_target: "ubuntu-24.04"                                # Target OS server. The installer picks the amd64 or arm64 build
enable_release_check: true                               # Hourly GitHub check for a newer DeployEx (optional, default: true)
log_format: "text"                                       # Logs of DeployEx: text, json, datadog, gcp or elastic (optional, default: text)
config_auto_apply: false                                 # Apply a change of this file as soon as it is seen, without the dashboard (optional, default: false)
peers_dns_query: "deployex.default.svc.cluster.local"    # DNS name that resolves to every DeployEx, to connect them (optional)

# Path Configuration (optional with defaults)
otp_tls_certificates: "/usr/local/share/ca-certificates" # Path to TLS certificates
install_path: "/opt/deployex"                            # DeployEx installation path (default: /opt/deployex)
var_path: "/var/lib/deployex"                            # DeployEx managed data path (default: /var/lib/deployex)
log_path: "/var/log/deployex"                            # DeployEx logs path (default: /var/log/deployex)
monitored_app_log_path: "/var/log/monitored-apps"        # Monitored apps log path (default: /var/log/monitored-apps)
monitored_app_log_stdout: false                          # Also write the output of the apps to the output of DeployEx, for a container (optional, default: false)

# Data Retention (optional with defaults)
metrics_retention_time_ms: 3600000                       # Metrics retention: 1 hour (default: 3600000)
logs_retention_time_ms: 3600000                          # Logs retention: 1 hour (default: 3600000)
releases_retention: 2                                    # Releases kept per app after a hot upgrade (default: 2, minimum: 2)

# ============================================================================
# EXTERNAL NOTIFICATIONS (optional)
# ============================================================================

notifications:
  # Webhook adapter — subscribe to every event using "all"
  - adapter: "webhook"                                   # Adapter: webhook, slack or pagerduty
    url: "https://example.com/hooks/deployex"            # HTTP POST destination
    enabled: true
    events:
      - "all"                                            # Expands to all supported events automatically

  # Webhook adapter — or list individual events
  - adapter: "webhook"
    url: "https://example.com/hooks/deployex-critical"
    enabled: true
    events:                                              # One or more of the supported events
      - "crash_restart"                                  # Monitored app crashed and was restarted
      - "deployment_started"                             # New deployment was initiated
      - "deployment_complete"                            # Deployment finished (success or failure)
      - "application_ready"                              # App reported itself running, whatever put it there
      - "deployment_shutdown"                            # App was force-terminated (will restart)
      - "watchdog_threshold_exceeded"                    # Resource reached the restart threshold, restarted or not
      - "watchdog_threshold_warning"                     # Resource crossed warning threshold (or normalized)
      - "certificate_renewed"                            # TLS certificate successfully renewed
      - "certificate_valid"                              # Periodic check found a still-valid certificate
      - "certificate_failed"                             # TLS certificate renewal failed
      - "config_changed"                                 # Upgradable config change detected in YAML
      - "config_change_applied"                          # Pending config changes successfully applied
      - "pre_command_failed"                             # A pre-command failed. Retries report each command once
      - "release_verification_failed"                    # The release of an application with a release_public_key was refused
      - "version_ghosted"                                # A version was ghosted, this host does not deploy it again
      - "pipeline_not_started"                           # A Broadway pipeline is down after a hot upgrade that succeeded
      - "deployment_rollback"                            # An instance starts to go back from a version ghosted here

  # Slack Incoming Webhook adapter
  - adapter: "slack"
    url: "https://hooks.slack.com/services/T.../B.../..." # Slack Incoming Webhook URL
    enabled: true
    events:
      - "crash_restart"
      - "deployment_complete"
      - "watchdog_threshold_exceeded"
    options:
      username: "DeployEx"                               # Bot display name (default: DeployEx)
      icon_emoji: ":rocket:"                             # Bot icon emoji (default: :robot_face:)

  # PagerDuty Events API v2 adapter
  - adapter: "pagerduty"
    enabled: true                                        # url: omit to use the default PagerDuty endpoint
    events:
      - "crash_restart"
      - "deployment_shutdown"
      - "watchdog_threshold_exceeded"
      - "certificate_failed"
    options:
      routing_key: "abc123def456..."                     # PagerDuty integration key (required)

# ============================================================================
# AUTHENTICATION (optional)
# ============================================================================
# Optional single sign-on. When absent, only the built-in password login is
# available. When client_id, redirect_uri and DEPLOYEX_OAUTH_CLIENT_SECRET are
# all set, the login page shows a provider button. With only some of them set,
# DeployEx logs a warning at startup and keeps the button off. Access is
# deny-by-default: only allow-listed emails or domains may sign in. The GitHub
# account's primary email must be verified and allowed. The client_secret is a
# secret, so it is not set here. Provide it through the secrets adapter as
# DEPLOYEX_OAUTH_CLIENT_SECRET. The auth section can be changed at runtime, but
# the client secret is read only when DeployEx starts.
# A domain entry trusts every GitHub account that has ever verified an address
# at that domain, including people who have left. Prefer allowed_emails, and
# remove the entry to end a person's access.
# allowed_emails and allowed_domains sign in as admins, read_only_emails and
# read_only_domains with read-only access: the applications, their versions,
# the logs and the documentation, and nothing that changes an application. The
# Terminal, Observer Web and Hot Upgrade pages are for admins. An email on both
# lists is an admin. The built-in admin user is always an admin.

auth:
  provider: "github"                                     # Provider: github
  client_id: "Ov23liExample"                             # GitHub OAuth App client id (not a GitHub App)
  redirect_uri: "https://deployex.example.com/auth/github/callback" # Required, the OAuth App callback, path /auth/github/callback
  allowed_emails:                                        # Exact emails allowed to sign in
    - "alice@example.com"
  allowed_domains:                                       # Whole domains allowed to sign in
    - "example.com"
  read_only_emails:                                      # Exact emails that sign in with read-only access (optional)
    - "bob@example.com"
  read_only_domains:                                     # Whole domains that sign in with read-only access (optional)
    - "partner.example.com"

# Or, with DeployEx behind Cloudflare Access: the token Cloudflare puts on every
# request is the sign-in, there is no login page. DeployEx checks its signature
# with the keys of the team, that it is for the team and for the application
# (audience), and that it has not expired. A user is an admin or has read-only
# access by the same lists of emails and domains, or by the groups the identity
# provider of the team says the user is in. A user with neither is not signed
# in. Nothing is kept on the server, so any DeployEx with the same secret takes
# the session. The built-in password login stays, for a request that does not
# come through Cloudflare. Service tokens are not signed in.

auth:
  provider: "cloudflare_access"                          # Provider: cloudflare_access
  team_domain: "myteam.cloudflareaccess.com"             # Required, the domain of the Cloudflare Access team
  audience: "f1e2d3c4b5a6..."                            # Required, the Application Audience (AUD) tag of the Access application
  admin_groups:                                          # Groups of the identity provider that sign in as admins (optional)
    - "deployex-admins"
  read_only_groups:                                      # Groups that sign in with read-only access (optional)
    - "engineering"
  allowed_emails:                                        # Exact emails that sign in as admins (optional)
    - "alice@example.com"
  read_only_emails:                                      # Exact emails that sign in with read-only access (optional)
    - "bob@example.com"

# ============================================================================
# AGENT API (optional)
# ============================================================================
# A JSON API and an event stream on their own port, off by default.
# Each request needs a bearer token from DEPLOYEX_API_TOKENS, a secret that the
# secrets adapter provides. The section is read when DeployEx starts. See the
# Agent API guide.

agent_api:
  enabled: true                                          # Turn the listener on (optional, default: false)
  port: 5002                                             # Listen port (optional, default: 5002)
  # certfile: "/etc/deployex/api.crt"                    # Serve only HTTPS (optional, with keyfile, must exist at boot)
  # keyfile: "/etc/deployex/api.key"                     # Private key of the certificate (optional, with certfile)

# ============================================================================
# DEPLOYEX MONITORING (optional)
# ============================================================================

monitoring:
  # Supported types are memory, atom, process and port, any other type is rejected. A type that
  # is not listed here is not monitored at all, while a listed type without thresholds falls
  # back to the defaults below
  # Host memory. Exceeding the restart threshold restarts the monitored application
  # consuming the most memory, not DeployEx
  - type: "memory"
    enable_restart: true           # Restart app if memory exceeds restart threshold (default: true)
    warning_threshold_percent: 75  # Issue warning at this memory usage (default: 75)
    restart_threshold_percent: 90  # Restart app at this memory usage (default: 90)
  # DeployEx own Beam VM limits. Exceeding the restart threshold terminates DeployEx
  # itself, which systemd then restarts, so enable_restart is opt-in
  - type: "atom"
    enable_restart: false          # Terminate DeployEx if the atom table exceeds the restart threshold (default: true)
    warning_threshold_percent: 75  # Issue warning at this atom table usage (default: 75)
    restart_threshold_percent: 90  # Terminate DeployEx at this atom table usage (default: 90)
  - type: "process"
    enable_restart: false          # Terminate DeployEx if the process count exceeds the restart threshold (default: true)
    warning_threshold_percent: 75  # Issue warning at this process count usage (default: 75)
    restart_threshold_percent: 90  # Terminate DeployEx at this process count usage (default: 90)
  - type: "port"
    enable_restart: false          # Terminate DeployEx if the port count exceeds the restart threshold (default: true)
    warning_threshold_percent: 75  # Issue warning at this port count usage (default: 75)
    restart_threshold_percent: 90  # Terminate DeployEx at this port count usage (default: 90)

# ============================================================================
# MONITORED APPLICATIONS
# ============================================================================

applications:
  # --------------------------------------------------------------------------
  # Application: myphoenixapp
  # --------------------------------------------------------------------------
  - name: "myphoenixapp"               # App name (Elixir app name format)
    language: "elixir"                 # App language: elixir, erlang, gleam, python, go, rust or nodejs (default: elixir)
    replicas: 2                        # Number of replicas (default: 3)

    # OTP distribution env (optional, default: false). For a non-BEAM language only (rust, go,
    # python): when true, DeployEx exports RELEASE_COOKIE and RELEASE_NODE to the process the
    # same way it does for a BEAM release, so the process can join the cluster on its own, as a
    # hidden node, and exchange messages with the BEAM applications DeployEx also runs. This is
    # unrelated to whether DeployEx itself can reach the app over OTP distribution (otp
    # readiness/liveness, hot upgrade) - those stay unavailable for a non-BEAM language either
    # way. Refused when the file loads for a language that already has a BEAM node of its own
    # (elixir, erlang, gleam). See Foundation.Language.Rust.
    #
    # If this deployment has mTLS on for OTP distribution (the default for a built release -
    # see the DEPLOYEX_OTP_TLS_ENABLED env var reference in the root README.md), the process
    # has to speak TLS too to join the cluster: wrap its TCP stream in mutual TLS using the
    # same certificate, key and CA DeployEx itself is configured with. See the "Joining OTP
    # distribution" section of the local-rust/local-go/local-python guide for the framing
    # detail that trips up a crate or library written against plain-TCP distribution, and
    # rust-elixir-cluster (https://github.com/deployex/rust-elixir-cluster) for a working
    # implementation.
    non_beam_distribution_env: false

    # Deployment Configuration (optional with defaults)
    deploy_rollback_timeout_ms: 600000 # Max deployment time before rollback, and max time for hot upgrade pre-commands to start and to run (default: 600000)
    deploy_schedule_interval_ms: 5000  # Check for new deployments interval (default: 5000)
    shutdown_timeout_ms: 5000          # Time the application has to stop by itself before it is killed (default: 5000)

    # Readiness Configuration (optional with defaults)
    readiness:
      type: "otp"                      # timeout, otp or http (default: otp)
      min_ready_ms: 30000              # Min time the application stays up before it counts as ready (default: 30000)
      # function: "MyApp.Health.ready?/0" # otp only, optional, calls this instead of checking boot status
      # scheme: "https"                # http only, optional (default: http)
      # port_key: "PORT"               # http only, required, must be a key in replica_ports
      # path: "/ready"                 # http only, required, must start with /

    # Crash Dump Configuration (optional with defaults)
    crash_dump:
      enabled: true                    # Write a crash dump under var_path when the VM crashes (default: true)
      keep: 3                          # Crash dumps kept for the application, the most recent ones (default: 3, minimum: 1)

    # Liveness Configuration (optional, disabled by default)
    liveness:
      type: "otp"                      # otp or http (default: otp)
      period_ms: 10000                 # Time between two probes of an instance, at least 1000 (default: 10000)
      failure_threshold: 3             # Consecutive failed probes before reporting a hung application (default: 3)
      enable_restart: false            # Restart the application once failure_threshold is reached (default: false)
      # scheme: "https"                # http only, optional (default: http)
      # port_key: "PORT"               # http only, required, must be a key in replica_ports
      # path: "/live"                  # http only, required, must start with /
    
    # Port Configuration (optional)
    replica_ports:                     # Each replica gets: base + replica_index
      - key: PORT
        base: 4000                     # First replica: 4000, second: 4001, etc.
    
    # Environment Variables (optional). Each value reaches the monitored app as written,
    # spaces and shell characters included, with no shell expansion.
    env:
      - key: MYPHOENIXAPP_PHX_HOST
        value: "myphoenixapp.com"
      - key: MYPHOENIXAPP_PHX_SERVER
        value: true
      - key: MYPHOENIXAPP_CLOUD_ENVIRONMENT
        value: "prod"
      - key: MYPHOENIXAPP_OTP_TLS_CERT_PATH
        value: "/usr/local/share/ca-certificates"
      - key: MYPHOENIXAPP_SECRETS_ADAPTER
        value: "aws"
      - key: MYPHOENIXAPP_SECRETS_PATH
        value: "myphoenixapp-prod-secrets"
      - key: AWS_REGION
        value: "sa-east-1"

    # Secrets (optional). The fields of a 1Password item, or the files of a directory, passed
    # to the monitored app as environment variables every time it starts. See
    # "Secrets from 1Password" and "Secrets from a directory"
    secrets:
      adapter: "1password-connect"     # 1password-connect, 1password-cli or directory
      path: "vaults/production/items/myphoenixapp"

    # Release signing (optional, disabled by default). The Ed25519 public key of the pipeline
    # that releases this application: the 32 bytes of the key in base64, or the PEM that
    # openssl writes. A list of keys accepts a release signed with any of them, for the time
    # of a rotation. When set, DeployEx verifies current.json.sig before it trusts anything
    # in current.json, and the tarball against the checksum signed there. A release that does
    # not verify is refused - see "Signing monitored-app releases". Absent, nothing is checked.
    release_public_key: "N8RvpCYmYm+0P40jbhrKGohv+P84Nsg82b/IrkxnPDY="

    # Oban (optional). Shows the background jobs of the application in the Oban page of the
    # dashboard, read from its database. See "Application Oban" and the Oban guide
    oban:
      database_url_env: "DATABASE_URL" # Environment variable that holds the address of the database (default: DATABASE_URL)
      ssl: true                        # Connect with TLS (default: false)
      cacertfile: "/etc/ssl/certs/database-ca.pem" # ssl only, optional, the CA the certificate of the database is checked against (default: the CAs of the system)
      pool_size: 2                     # Connections DeployEx keeps open, plus one to listen (default: 2)
      prefix: "public"                 # Schema of the Oban tables (default: public)
    
    # Application-Level Monitoring (optional with defaults)
    # Supported types are atom, process and port, any other type is rejected
    monitoring:
      - type: "atom"                   # Monitor atom table usage
        enable_restart: true           # Restart if exceeded (default: true)
        warning_threshold_percent: 75  # Warning threshold (default: 75)
        restart_threshold_percent: 90  # Restart threshold (default: 90)
      - type: "process"                # Monitor process count
        enable_restart: true
        warning_threshold_percent: 75
        restart_threshold_percent: 90
      - type: "port"                   # Monitor port usage
        enable_restart: true
        warning_threshold_percent: 75
        restart_threshold_percent: 90

    # Application-Level Certificates configuration
    certificates: 
      - type: "domains"
        domains: ["*.calori.com.br" , "*.hub.calori.com.br" ] # Domains included in the certificate
        certificate_check_interval_ms: 86400000               # Periodic renewal check interval
        dns_propagation_timeout_ms: 120000                    # DNS propagation configuration  
        dns_check_interval_ms: 5000
        renew_before_days: 30                                 # Renew certificate before expiration
        dns_provider: "cloudflare"                            # DNS provider (Supports route53 or cloudflare)
        dns_options: 
          ttl: 10 
          zone: "Z0123456789ABCDEFG"
          api_token: "ABC123GHB"                              # For cloudflare only
        acme_provider: "lets_encrypt"                         # ACME provider (Supports lets_encrypt)
        acme_options: 
          contact_email: "myapp@mydomain.com" 
          url: "https://acme-v02.api.letsencrypt.org/directory" 
          key_size: 2048
          propagation_timeout_ms: 120000
          check_interval_ms: 2000
        importer: "route53"                                   # Certificate deployment/import (Supports route53)
        importer_options: 
          certificate_arn: "arn:aws:acm:us-east-1:123456789012:certificate/xxxxxxxx"
        storage_options:                                      # Optional, write the certificate to disk on renewal
          certificate_path: "/etc/ssl/myapp/host.pem"
          private_key_path: "/etc/ssl/myapp/host-key.pem"

  # --------------------------------------------------------------------------
  # Application: myapp
  # --------------------------------------------------------------------------
  - name: "myapp"
    language: "elixir"
    replicas: 2
    
    replica_ports:
      - key: PORT
        base: 4040
    
    env:
      - key: MYAPP_PHX_HOST
        value: "myapp.com"
      - key: MYAPP_PHX_SERVER
        value: true
      - key: MYAPP_CLOUD_ENVIRONMENT
        value: "prod"
      - key: MYAPP_OTP_TLS_CERT_PATH
        value: "/usr/local/share/ca-certificates"
      - key: MYAPP_SECRETS_ADAPTER
        value: "aws"
      - key: MYAPP_SECRETS_PATH
        value: "myapp-prod-secrets"
      - key: AWS_REGION
        value: "sa-east-1"
```

## Secrets from 1Password

DeployEx can read secrets from 1Password in two places:

- **Its own secrets**, with `secrets_adapter` and `secrets_path` at the top of the file, like the `aws`, `gcp` and `env` adapters.
- **The secrets of a monitored application**, with the `secrets` section of the application. DeployEx reads them every time it starts the application and passes them to it as environment variables. This is what the 1Password Kubernetes operator does with a Secret and `envFrom`.

Both take the same two values. The adapter says how 1Password is reached, the path says which item holds the secrets:

```yaml
secrets_adapter: "1password-connect"
secrets_path: "vaults/production/items/deployex"

applications:
  - name: "myphoenixapp"
    secrets:
      adapter: "1password-connect"
      path: "vaults/production/items/myphoenixapp"
```

### The item

The path is `vaults/<vault>/items/<item>`, the format of the operator's `item-path` annotation.
Each part is a name or an ID, and a name cannot contain a `/`.
When several vaults or items share a name the oldest one is used, as the operator does.

Each field of the item is one secret: the label of the field is its name and the value of the field is its value.
For DeployEx's own secrets the labels are the names in the README, such as `DEPLOYEX_SECRET_KEY_BASE`.
For an application they are the names of the environment variables it reads, such as `DATABASE_URL`.

- A field without a value is left out, and when two fields have the same label the later one wins. The operator does the same.
- The notes of the item, its URLs and its file attachments are not read. The operator does read them.
- A field of an application is left out when its label is not a valid environment variable name, or starts with `RELEASE_` or `DEPLOYEX_`, which DeployEx removes from the environment of every application it starts. The labels left out are logged, values never are.

### Reaching 1Password

| Adapter | How | Needs |
|---|---|---|
| `1password-connect` | The REST API of a [1Password Connect server](https://developer.1password.com/docs/connect/) | `OP_CONNECT_HOST` (for example `http://connect.internal:8080`) and `OP_CONNECT_TOKEN` |
| `1password-cli` | The `op` command line tool, version 2.30 or later, in the `PATH` of DeployEx | `OP_SERVICE_ACCOUNT_TOKEN`, a [service account](https://developer.1password.com/docs/service-accounts/) token. `op` uses a Connect server instead when `OP_CONNECT_HOST` and `OP_CONNECT_TOKEN` are set |

These are the variable names the 1Password tools use, and they are read from the environment of DeployEx.
They cannot come from the secrets adapter, which is what they give access to.
On a host installed with `deployex.sh`, give them to the service with a systemd drop-in that points to a file only root can read:

```bash
sudo install -d -m 0700 /etc/systemd/system/deployex.service.d
sudo install -m 0600 /dev/null /etc/systemd/system/deployex.service.d/onepassword.env
sudoedit /etc/systemd/system/deployex.service.d/onepassword.env
# OP_CONNECT_HOST=http://connect.internal:8080
# OP_CONNECT_TOKEN=...
printf '[Service]\nEnvironmentFile=/etc/systemd/system/deployex.service.d/onepassword.env\n' |
  sudo tee /etc/systemd/system/deployex.service.d/onepassword.conf
sudo systemctl daemon-reload
sudo systemctl restart deployex.service
```

- **Use `EnvironmentFile=`, not `Environment=`.** systemd shows the `Environment=` lines of a unit to every user of the host, with `systemctl show`, whatever the mode of the file they are written in. Of an `EnvironmentFile=` it shows only the path.
- **`deployex.sh --install` and `--update` keep the drop-in**, they only rewrite the unit file. `--uninstall` removes the whole `deployex.service.d` directory, the credentials with it.
- **`deployex.sh` warns when they are missing.** On `--install` and `--update`, when the YAML uses a 1Password adapter and the service is not given the variables that adapter needs, or `op` is not installed for `1password-cli`, it prints a warning before it starts the service. It reads the names of the variables, never their values.

A monitored application starts as a child of DeployEx, so DeployEx removes these three variables from the environment of every application it starts.
An application that needs 1Password credentials of its own gets them as fields of its item.

### What to expect for an application

- **The secrets are read at every start**: a full deployment, a restart from the dashboard and a restart after a crash. A value changed in 1Password reaches the application at its next start.
- **A hot upgrade reads them again.** The application keeps its OS process, so DeployEx puts the secrets in the environment of the running node before it resolves the configuration of the new version: a changed value and a new secret are set, and a secret that left the item is removed. What the new `runtime.exs` reads is then what the item holds now.
- **A name the YAML sets is left alone on a hot upgrade.** The `env` and the ports of the application, and `PATH`, win over a secret with the same name at a start, so a hot upgrade neither sets nor removes them.
- **A hot upgrade changes the configuration, not what already used it.** The application gets the keys that changed in `config_change/3`. A value read on each use is the new one from then on. A value a process took when it started, such as the password of a database pool, stays until that process restarts, which the application does from `config_change/3` or a restart from the dashboard does.
- **A hot upgrade goes on when the secrets cannot be refreshed.** The node keeps the secrets it has and DeployEx logs a warning. A release that needs a secret the node does not have then fails to resolve its configuration and is not installed.
- **An application is not started without its secrets.** When the item cannot be read at the first start of an instance, DeployEx logs why and tries again, as it does for a failing pre-command.
- **A restart does not depend on 1Password being reachable.** When the item cannot be read at a later start, the instance starts with the secrets of its previous start and DeployEx logs a warning. They are kept in memory, and not across a restart of DeployEx.
- **The pre-commands get the same secrets**, so a migration can reach the database.
- **The values are not written anywhere.** They are passed in the environment of the process, not on its command line, and they are not in the logs, the dashboard or the Agent API. The dashboard shows only the adapter and the path.

## Secrets from a directory

DeployEx can also read secrets from a directory of files, one secret per file: the file's name is the secret's name, and its content is the value.
This is how a Kubernetes Secret appears once mounted as a volume, so the same adapter reads a plain Kubernetes Secret, one kept in sync by the [External Secrets Operator](https://external-secrets.io), or one written to disk by the [Vault Agent injector](https://developer.hashicorp.com/vault/docs/platform/k8s/injector) or the [Vault Secrets Store CSI driver](https://developer.hashicorp.com/vault/docs/platform/k8s/csi), with no code of its own for any of them: by the time the files are on disk, DeployEx cannot tell which one put them there.

As with 1Password, both of DeployEx's own secrets and the secrets of a monitored application take an adapter and a path, here the path to the directory:

```yaml
secrets_adapter: "directory"
secrets_path: "/etc/deployex/secrets/deployex"

applications:
  - name: "myphoenixapp"
    secrets:
      adapter: "directory"
      path: "/etc/deployex/secrets/myphoenixapp"
```

### The directory

- A name that starts with `.` is skipped. This is what a Kubernetes Secret volume needs: alongside each key it mounts, it keeps a hidden `..data` symlink and a hidden, timestamped directory it uses to update every file at once, and both are skipped along with any other dotfile.
- A file with one trailing newline has it removed, since an editor or `kubectl create secret generic --from-file` commonly adds one that is not part of the value. A file with no trailing newline, or with other trailing whitespace, is read as it is.
- For DeployEx's own secrets the file names are the ones in this README, such as `DEPLOYEX_SECRET_KEY_BASE`. For an application they are the names of the environment variables it reads, such as `DATABASE_URL`.
- A file whose name is not a valid environment variable name, or starts with `RELEASE_` or `DEPLOYEX_`, which DeployEx removes from the environment of every application it starts, is left out of an application's secrets. The names left out are logged, values never are.

### On Kubernetes

Mount the Secret at the path named by `secrets_path` or an application's `path`, read-only, and give DeployEx no other access to it:

```yaml
volumes:
  - name: myphoenixapp-secrets
    secret:
      secretName: myphoenixapp-prod-secrets
containers:
  - name: deployex
    volumeMounts:
      - name: myphoenixapp-secrets
        mountPath: /etc/deployex/secrets/myphoenixapp
        readOnly: true
```

A `SecretStore` and an `ExternalSecret` of the External Secrets Operator, or the Vault Agent injector's annotations, write to the same kind of path, a directory DeployEx reads with no change to the YAML above.

What a monitored application can expect from its secrets (read at every start, refreshed on a hot upgrade, never written anywhere) is the same as with 1Password, see [What to expect for an application](#what-to-expect-for-an-application) above - it is a property of DeployEx, not of the adapter.

### An application that reads its own secrets

The `secrets` section is not the only way for an application to get fresh secrets on a hot upgrade.
An application whose release has a [Config Provider](https://hexdocs.pm/elixir/Config.Provider.html) that reads its secrets itself, from 1Password, AWS or anywhere else, needs nothing from DeployEx for it:

```elixir
releases: [
  myphoenixapp: [
    config_providers: [{Myphoenixapp.SecretsProvider, "myphoenixapp-prod-secrets"}]
  ]
]
```

DeployEx runs the Config Providers of the application again on every hot upgrade, on the running node, and applies what they return, see [What happens to configuration during a hot-upgrade](/guides/docs/hot-upgrades/README.md#what-happens-to-configuration-during-a-hot-upgrade).
A provider that reads the secret store returns what it holds at that moment, and the application gets the keys that changed in `config_change/3`.

How the two compare:

| | `secrets` section | Config Provider of the application |
|---|---|---|
| Who reads the secret store | DeployEx | The application, with its own credentials |
| Where the values end up | The environment of the OS process, then the configuration through `runtime.exs` | The configuration of the application, never its environment |
| On a start | Read by DeployEx before the application starts. A restart falls back to the secrets of the previous start | Read by the application while it boots. A store that cannot be reached stops the boot |
| On a hot upgrade | Read again and set on the running node | Read again by the provider |
| When the store cannot be reached on a hot upgrade | The upgrade goes on with the secrets the node has | The provider fails, and the release is not installed |

Three things to know about a provider on a hot upgrade:

 * It runs on the node as it is, in the version that is being replaced. A fix to the provider itself only takes effect after a full deployment.
 * It runs in a system that is already started. A provider that starts a process under a fixed name, such as an HTTP client pool, has to tolerate that process already being there.
 * It changes the configuration, not what already used it, as with the `secrets` section.

Both can be used by the same application: the provider runs after the environment is set, so it can read from it.

## Signing monitored-app releases

DeployEx deploys whatever `current.json` and release tarball its storage (S3, GCS, Azure Storage, a local path) hands it.
By default nothing is checked, so whoever can write to that storage decides what runs: a leaked storage credential or a compromised step of a pipeline is enough.

Setting `release_public_key` on an application (see [Configuration Structure](#configuration-structure)) makes DeployEx accept only the releases signed by the holder of the matching private key, for that application only.
Every other application is unaffected.

DeployEx does not build or sign releases, the pipeline of the application does.
The [`deployex/current-json`](https://github.com/deployex/current-json) action writes and signs `current.json` in one step, and [`deployex/myphoenixapp`](https://github.com/deployex/myphoenixapp) uses it.
The rest of this section is what it does, to do the same by hand or in another CI.

### What is signed

The pipeline publishes two files at `versions/<app>/<env>/`:

- `current.json`, with the fields below.
- `current.json.sig`, the Ed25519 signature of the exact bytes of `current.json`: the 64 bytes that `openssl` writes, or their base64, which is what `cosign sign-blob` and most tools write.

```json
{
  "app": "myphoenixapp",
  "env": "prod",
  "version": "1.2.3",
  "checksum": "9f2c4e0a...",
  "signed_at": 1796000000,
  "pre_commands": ["eval MyApp.Release.migrate"],
  "hot_upgrade_config_change": true
}
```

| Field | Required with a key | What DeployEx checks |
|---|---|---|
| `app` | yes | It is the `name` of the application in `deployex.yaml`. A file signed for another application is refused, even with the same key. |
| `env` | yes | It is the `account_name` of `deployex.yaml`, the `<env>` of the path. A file signed for staging is refused in production, even with the same key. |
| `version` | yes | As without a key: the version to run. |
| `checksum` | yes | The sha256 of `dist/<app>/<app>-<version>.tar.gz`, in hexadecimal. The tarball is downloaded and compared with it before it is unpacked. |
| `signed_at` | yes | The time the file was signed, in seconds since 1970. A file signed before the release this host deployed last is a replay, and is refused. |
| `pre_commands`, `hot_upgrade_config_change`, `hash` | no | As without a key. They are covered by the signature like the rest of the file. |

One signature covers everything: it authenticates what the file says, and `checksum` authenticates the tarball.
The signature alone says who wrote a file, not where it belongs or when: `app`, `env` and `signed_at` are what stops a valid file from being used somewhere else, or again later.

### What happens to a release that does not verify

It is refused: the application goes on with the version it runs, and nothing of the refused `current.json` is used, its `pre_commands` included.
DeployEx reads the file again at each check, so the release is deployed as soon as it verifies.

A refusal is logged and sent as the `release_verification_failed` notification, with its `reason`, once it was refused for the same reason at two checks in a row, and again when the reason changes, not at each check.
One check alone is not reported: `current.json` and its signature are two uploads, and a check that falls between them reads a file and a signature that do not belong together.

| `reason` | Meaning |
|---|---|
| `current_json_not_found` | `current.json` could not be read. |
| `signature_not_found` | `current.json.sig` could not be read: the release is not signed. |
| `signature_malformed` | `current.json.sig` is not 64 bytes, nor the base64 of 64 bytes. |
| `signature_invalid` | The file was not signed with a `release_public_key` of this application, or was changed after it was signed. |
| `current_json_invalid` | The signed file is not a JSON object. |
| `app_mismatch` | `app` is missing, or names another application. |
| `env_mismatch` | `env` is missing, or names another environment. |
| `checksum_missing` | `checksum` is missing, or is not a sha256 in hexadecimal. |
| `signed_at_missing` | `signed_at` is missing, or is not a number of seconds. |
| `replayed` | The file was signed before the release this host deployed last. |
| `manual_version_not_verified` | The version pinned in manual mode was deployed before the application had a key. |

A tarball that does not match the signed `checksum` fails that deployment, like any other download that fails.

Three things to know:

- **Going back to a version means signing it again.** Putting back the `current.json` and the signature of a previous release is what a replay is. The pipeline publishes the previous version with a new `signed_at`, which `current-json` does when it runs again for that version.
- **Releases are signed in the order they are published.** Two pipelines that finish out of order leave the older signature as the last one written, and the hosts that already deployed the newer one refuse it. Serialize the release job, as with a `concurrency` group in GitHub Actions.
- **Manual mode deploys what was verified.** A version pinned from the dashboard is one this host deployed, and it kept the checksum that was signed then: the tarball is downloaded again and compared with it. A version deployed before the key was set has no checksum, and is refused with `manual_version_not_verified`.

### Generating the keypair

```bash
openssl genpkey -algorithm Ed25519 -out release-signing-key.pem
openssl pkey -in release-signing-key.pem -pubout -out release-signing-key.pub
```

`release-signing-key.pub` is what goes in `release_public_key`, as it is:

```yaml
    release_public_key: |
      -----BEGIN PUBLIC KEY-----
      MCowBQYDK2VwAyEAN8RvpCYmYm+0P40jbhrKGohv+P84Nsg82b/IrkxnPDY=
      -----END PUBLIC KEY-----
```

or on one line, the 32 bytes of the key in base64:

```bash
openssl pkey -in release-signing-key.pem -pubout -outform DER | tail -c 32 | base64
```

Keep `release-signing-key.pem` out of the repository and out of the logs of the pipeline: store it as a secret of the CI, or in a secrets manager.
Use one key for each environment. `env` already stops a file signed for staging from being deployed in production, and a key of its own means that a staging key that leaks signs nothing for production.

### Signing a release, as a build step

```bash
# $APP is the name of the application in deployex.yaml, $ENV its account_name,
# $VERSION the version of this release and $TARBALL its tarball, uploaded to dist/<app>/
CHECKSUM=$(sha256sum "$TARBALL" | awk '{print $1}')
jq -n --arg app "$APP" --arg env "$ENV" --arg version "$VERSION" \
  --arg checksum "$CHECKSUM" --argjson signed_at "$(date -u +%s)" \
  '{app: $app, env: $env, version: $version, checksum: $checksum, signed_at: $signed_at}' > current.json

openssl pkeyutl -sign -rawin -inkey release-signing-key.pem \
  -in current.json -out current.json.sig

# Upload the tarball to dist/<app>/ first, then current.json and current.json.sig
# to versions/<app>/<env>/.
```

Any `pre_commands` or `hot_upgrade_config_change` the release needs go into the same `jq` call.
Upload the tarball before the two files: once they verify, a host downloads it at its next check.

### Rotating the key

`release_public_key` takes a list, and a release signed with any key of the list is accepted:

```yaml
    release_public_key:
      - "N8RvpCYmYm+0P40jbhrKGohv+P84Nsg82b/IrkxnPDY=" # the key in use
      - "q6mCPDIAwfYDYPSLWdLKA3bJYzJmHXMm4MdvX9nA4Zo=" # the next one
```

1. Add the new public key to the list, and restart DeployEx: this field is not picked up by the runtime upgrade watcher, see [Runtime Configuration Upgrades](#runtime-configuration-upgrades).
2. Change the private key the pipeline signs with.
3. Once a release signed with the new key is deployed, remove the old key from the list, and restart DeployEx.

After a key leaked, skip the overlap: replace the key in the list, restart DeployEx, then sign with the new one. Releases signed with the old key are refused from the restart on.

## Running behind a TLS-terminating proxy

DeployEx can run behind anything that terminates TLS and forwards plain HTTP to the box: an
AWS ALB with ACM, a CDN edge, or nginx on the same host. `port` is where DeployEx listens. Two
optional endpoint keys describe the public address:

- `scheme` sets the public URL scheme and port: `"https"` gives port 443 and `"http"` gives
  port 80. Without it, a release keeps its built-in public URL, `https` on port 443.
- `check_origin` sets the origin check for LiveView sockets. The default already works behind
  a proxy, because it compares only the origin host with `hostname`. Give a list of allowed
  origins when the dashboard is also reached by another host name. Each entry needs a host that
  `URI.parse/1` can read, so write `"//host"` or `"https://host"`, not a bare `"host"`. Set
  `false` only as a last resort, because it turns off the check.

DeployEx loads both keys at boot and stops with an error if a value is not supported.

```yaml
hostname: "deployex.myphoenixapp.com"
port: 5001            # what DeployEx listens on behind the proxy
scheme: "https"       # what the public request arrives as
check_origin: ["//deployex.myphoenixapp.com", "//deployex-alb.example.com"]
```

DeployEx does not trust `X-Forwarded-*` headers, so `conn.scheme`, host, and port show the
request from the proxy.

## Runtime Configuration Upgrades

DeployEx supports **runtime configuration upgrades** for certain settings, enabling dynamic updates without service interruption. Changes are automatically detected, validated, and presented in the UI for approval.

### Upgradable Configuration Fields

These fields can be modified and applied at runtime without restarting DeployEx:

#### DeployEx Level (Runtime Upgradable)
- `logs_retention_time_ms` - Log data retention period
- `metrics_retention_time_ms` - Metrics data retention period
- `releases_retention` - Releases kept per app after a hot upgrade (minimum 2)
- `monitoring` - DeployEx monitoring settings (host memory, atom, process, port thresholds)
- `notifications` - External notification channels (workers are stopped and restarted on apply)
- `auth` - Single sign-on settings: enable or disable it, change the provider settings, or add and remove allowed emails and domains (see below)

#### Authentication

Adding the `auth` section enables single sign-on, and removing it disables it, without a restart.
Allowed emails and domains can be added or removed the same way.
After the change is applied, every request checks the session against the new settings.
Open pages of a user who is no longer allowed, or of any SSO user when SSO is disabled, are redirected to the login page.
Password logins are not affected.

The `DEPLOYEX_OAUTH_CLIENT_SECRET` secret is read only when DeployEx starts.
To enable single sign-on without a restart, provide the secret before DeployEx starts, even if the `auth` section is added later.
If the secret is missing when the `auth` section is applied, DeployEx logs a warning and the sign-in button stays hidden.

#### Application Level (Runtime Upgradable)
- `monitoring` - Application monitoring settings (atom, process, port thresholds)
- `certificates` - Application certificate settings (acme, dns provider, importer)
- `language` - Application language (Elixir, Erlang, Gleam)
- `replicas` - Number of application instances
- `deploy_rollback_timeout_ms` - Deployment rollback timeout. A hot upgrade also gives its pre-commands this long to start, and this long to run once they start
- `shutdown_timeout_ms` - How long the application has to stop by itself. To stop it, DeployEx sends it a SIGTERM, which starts the shutdown of the VM, and waits for its process to be gone. What is left after this time is killed, and a warning is logged. It is used wherever an application is stopped: the previous instance of a full deployment, a restart from the dashboard or by the watchdog, a deployment that is rolled back, and when DeployEx itself is stopped. Give it the time the application needs to finish what it is doing, to drain its connections in `prep_stop/1` for instance. Where something else stops DeployEx, it has to wait at least as long: `terminationGracePeriodSeconds` of a Kubernetes pod, `TimeoutStopSec` of a systemd unit. `0` kills the application at once, as DeployEx did before this option
- `deploy_schedule_interval_ms` - Deployment check interval
- `replica_ports` - Port configuration for replicas
- `env` - Environment variables
- `readiness` - When a started application counts as ready, which is when the previous version stops. Applied on the next deployment. See [Application Readiness](#application-readiness)
- `crash_dump` - Whether an instance writes a crash dump and how many are kept. Applied at the next start of an instance. See [Crash Dumps](#crash-dumps)
- `secrets` - Where the application's secrets are read from. Applied on the next deployment, an instance that already runs keeps the secrets it was started with. See [Secrets from 1Password](#secrets-from-1password)

`liveness`, `oban` and `release_public_key` are not on this list yet: a change to them only takes effect after DeployEx itself restarts, it is not picked up by the runtime upgrade watcher. See [Application Liveness](#application-liveness), [Application Oban](#application-oban) and [Signing monitored-app releases](#signing-monitored-app-releases).

#### Application Readiness

The rollback window closes and the previous version stops when the new instance counts as ready.
`deploy_rollback_timeout_ms` is the deadline: a version that does not get ready in time is ghosted and the previous version keeps running.

- `timeout` - The OS process stays up for `min_ready_ms`. This does not check the application, so one that stays up but never serves still replaces the previous version.
- `otp` (default for Elixir, Erlang and Gleam) - The OS process stays up for `min_ready_ms`, and the node reports over OTP distribution that its boot script finished. This requires no change to the application, but it does not check that the application is serving requests or can reach its dependencies. A Gleam application boots from `-eval`, after the boot script, so for Gleam this only checks that the node is up and answering, not that `main` finished its own setup. With `function` set to a string in `Module.function/0` form, DeployEx calls that function on the node instead of checking boot status, and is ready only when it returns `true`. A missing function, an exception, or a timeout each count as not ready, and the function must return within 1 second. The function format for Erlang and Gleam modules is not yet decided, so `function` is only supported for `language: "elixir"` applications today; the YAML fails to load when `function` is set for any other language. Python, Go, Rust, and any language DeployEx has no adapter for, have no node to ask, so `otp` is refused outright for them when the YAML loads - see the next paragraph.
- `http` - The OS process stays up for `min_ready_ms`, and DeployEx requests `<scheme>://127.0.0.1:<port><path>` on the instance and expects a 2xx response. `port` comes from `replica_ports`, selected by `port_key`, which is validated to be one of its keys when the YAML loads. `path` must start with `/` and is also validated at load. With `scheme: "https"` the probe does not verify the certificate, because it connects by IP address and the certificate is issued for the application's domain. Redirects are not followed and count as a failure, so an application that redirects HTTP to HTTPS must use `https` or exclude the probe path from the redirect. The endpoint should check that the application can serve requests, including reachability of dependencies such as a database or cache.

With no `readiness` section at all, the default is `otp` for Elixir, Erlang and Gleam: DeployEx promotes a version the moment its node answers over OTP distribution, whether or not it can actually serve a request.
A release that boots cleanly but answers every request with an error, because of a bad port, a bad route, or anything else below the OTP layer, is promoted anyway, and the previous (good) version is stopped once it is.
DeployEx logs a warning naming the application at every config load, for exactly this case - set `http` or an `otp` `function` for any application where that distinction matters. This repeats at each periodic config check (every 30 seconds by default) while a change to the file is pending but not yet applied. For an application with no HTTP endpoint, and where `function` does not apply either (it is only supported for `language: "elixir"`, so it is not an option for Erlang or Gleam), set an explicit `readiness: {type: "otp"}` to keep the same boot check without the warning.

Python, Go, Rust and Node.js applications have no node for DeployEx to ask at all, so `otp` is not an option for them - the YAML fails to load with `readiness type "otp" not supported for language ..., which has no node to ask` if it is set. With no `readiness` section, they default to `timeout` instead, with the same warning logged (naming `timeout`, not `otp`, as what was defaulted to); set `http` explicitly to catch a release that starts but does not actually serve.

#### Application Liveness

Liveness runs after the application is already ready, and is disabled when the `liveness` section is left out. It does not gate a deployment, readiness already did that: it reports, and optionally recovers, an application that stops answering after it was promoted.

- `otp` (default) - Runs the same boot-status check as the `otp` readiness probe with no `function`, after the application is ready. It tells that the node is up and answering over OTP distribution, not that the application still serves requests. Refused at load for Python, Go, Rust, Node.js, and any language DeployEx has no adapter for, the same as an `otp` readiness - `http` is the only option for a `liveness` section on one of them.
- `http` - DeployEx requests `<scheme>://127.0.0.1:<port><path>` on the instance and expects a 2xx response, the same request the `http` readiness probe makes and with the same `scheme`, `port_key` and `path` fields, validated the same way when the YAML loads. Use a path of its own, such as `/live`, that answers without reaching any dependency, and not the path of the readiness probe.
- `period_ms` - Time between two probes of an instance, 10 seconds by default and at least 1 second. Each probe waits up to 1 second for its answer. With the defaults, an application that stops answering is reported after about 30 seconds.
- `failure_threshold` - Consecutive failed probes before DeployEx reports the application as hung, through a `liveness_probe_failed` notification. A probe that recovers before reaching the threshold is not reported.
- `enable_restart` - Whether DeployEx restarts the application once `failure_threshold` is reached. Off by default: the BEAM already restarts a crashed process on its own, and restarting every replica during a shared dependency outage would make the outage worse.

A liveness probe should never check an external dependency, such as a database or a cache. A dependency outage would then fail every replica's probe at once, and restarting all of them cannot fix an outage that is not theirs. Dependency checks belong in readiness instead, where a version that cannot reach its dependencies at boot is ghosted rather than replacing a version that could.

#### Application Oban

An application that runs background jobs with [Oban](https://hexdocs.pm/oban) can have them in the dashboard: the **Oban** page shows [Oban Web](https://hexdocs.pm/oban_web) for each application that has an `oban` section, and is not offered when none has one. `oban: {}` takes every default. DeployEx reads the jobs from the database of the application, not from its node. See the [Oban guide](../oban/README.md) for what a user can do there and what the application needs.

- `database_url_env` - The environment variable that holds the address of the database, `DATABASE_URL` by default. The address itself is never written in the YAML. DeployEx looks for the variable where the application gets it from: its `secrets`, then its `env`, then the environment DeployEx runs with.
- `ssl` - Connects with TLS and checks the certificate of the database, against the CAs of the system or against `cacertfile` when it is set.
- `pool_size` - The connections DeployEx keeps open to the database, 2 by default. It opens one more to listen for notifications. They are opened the first time the page of the application is visited, so an application nobody looks at costs none.
- `prefix` - The schema the Oban tables are in, when the application sets a `prefix` for Oban.

#### Application Certificates

DeployEx supports automatic TLS certificate provisioning, renewal, and deployment using ACME providers such as Let's Encrypt. Certificates are configured per application through the certificates field. This allows applications to manage HTTPS certificates without requiring external automation.

#### Writing the certificate to disk

`importer` hands the certificate to a cloud service, which covers a load balancer terminating TLS but not a process that has to read the certificate from the filesystem. `storage_options` covers that case: give it the paths and DeployEx writes them every time the certificate is renewed.

```yaml
storage_options:
  certificate_path: "/etc/ssl/myapp/host.pem"
  private_key_path: "/etc/ssl/myapp/host-key.pem"
```

Both keys are optional and independent: give one and only that file is written. Writing only the certificate is the useful case, for something that needs to present the chain without holding the key. Omitting both, or omitting `storage_options` entirely, disables the export.

The certificate is written as a full chain, leaf first followed by the intermediates, with mode `0644`. The private key is written with mode `0600`.

> [!IMPORTANT]
> DeployEx runs as the unprivileged `deployex` user, so the destination directory has to be writable by it. Paths such as `/etc/ssl` are root owned and will fail with `:eacces` until permission is granted:
> ```bash
> install -d -o deployex -g deployex -m 0750 /etc/ssl/myapp
> ```
> A failure to write is logged but does **not** fail the renewal. The certificate has already been issued and imported at that point, and failing would make the manager retry and reissue against the Let's Encrypt weekly limit.

The same export is available on demand, which is useful for placing an already issued certificate without waiting for a renewal:

```elixir
Foundation.Certificate.export_to_files("myapp", "/etc/ssl/myapp/host.pem", "/etc/ssl/myapp/host-key.pem")
```

### Non-Upgradable Configuration Fields

These fields require a **full DeployEx restart**:

#### Core System Configuration
- `account_name` - Cloud/Environment identifier
- `hostname` - DeployEx hostname
- `port` - DeployEx port

#### Infrastructure Configuration
- `release_adapter` - Release distribution adapter
- `release_bucket` - Release bucket name
- `secrets_adapter` - Secrets provider
- `secrets_path` - Secrets path
- `aws_region` - AWS region
- `google_credentials` - GCP credentials path
- `azure_storage_account` - Azure Storage account name
- `azure_storage_account_key_path` - Path to a file holding the Azure Storage account key
- `agent_api` - Agent API listener, port and TLS files

#### System Requirements
- `version` - DeployEx version
- `otp_version` - OTP version
- `otp_tls_certificates` - TLS certificate path
- `os_target` - Target operating system
- `enable_release_check` - GitHub check for a newer DeployEx release
- `log_format` - The format of the logs DeployEx writes to its output. `text` is the default. `json`, `datadog`, `gcp` and `elastic` write one JSON object a line, in the shape of the [LoggerJSON](https://hexdocs.pm/logger_json) formatter of that name, each with `service: "deployex"`, which is `service.name` with `elastic`. This only shapes DeployEx's own lines: with `monitored_app_log_stdout`, the lines of the applications land in the same output exactly as the application wrote them, with no `service` field or any structure of their own, whatever `log_format` is set to. A collector reading the combined stream has a `service` field to split on for DeployEx's lines, not for the applications'. The few lines the VM logs while it boots, before the YAML is read, stay text. A value that is not one of these stops DeployEx when it starts, and is logged as an error when the file is changed while it runs
- `config_auto_apply` - DeployEx reads this file again every thirty seconds. A change of a value that can change while it runs is then pending, and is applied from the dashboard, by default. With `true` it is applied as soon as it is seen, by every DeployEx that reads the file, which is what a file that is reviewed before it gets there needs: a Kubernetes ConfigMap kept in a repository, for instance, where each pod has its own DeployEx and no one opens each dashboard. The value is the one of the file that was just read, so it can be turned on and off with the same change. A file that does not parse is not applied either way, and the next read tries again
- `peers_dns_query` - A DNS name that resolves to the address of every DeployEx, the headless Service of a Kubernetes StatefulSet for instance. Each DeployEx resolves it every five seconds and connects to the others, and the applications they run are then connected to each other too, with nothing in them for it. Not set, a DeployEx does not look for others. DeployEx names its nodes with short names, so the short host name of each one has to resolve from the others: on Kubernetes, a StatefulSet with a headless Service, and that Service in the DNS search list of the pods (`dnsConfig.searches`). Where it does not, the pods of a Deployment for instance, start DeployEx with the environment variable `DEPLOYEX_NODE_HOST` set to the address of its host, on Kubernetes `status.podIP` through the downward API. DeployEx and the applications it runs then have long names, `deployex@10.244.0.14`, and a peer is reached at its address. It is an environment variable and not a key of this file because the node is named before the file is read, and its value is not the same on every host. An Elixir application needs nothing for it. An Erlang release has to name its node with `-name ${RELEASE_NODE}` in its `vm.args`
- `strict_readiness` - `false` by default. With `true`, an application that has `replica_ports` configured but no explicit `readiness` section fails to load, instead of defaulting to an OTP boot check that cannot tell a release that boots from one that is actually serving - see [Application Readiness](#application-readiness). At boot this stops DeployEx from starting, naming the application; at a periodic reload it is an error like any other malformed value, logged, with the previous config kept and the file read again at the next check. `readiness: {type: otp}` on the application keeps the boot-only check, written as a choice instead of left absent.

#### Installation Paths
- `install_path` - DeployEx installation directory
- `var_path` - Managed data directory
- `log_path` - DeployEx logs directory
- `monitored_app_log_path` - Monitored apps logs directory
- `monitored_app_log_stdout` - Also writes what the applications print to the output of DeployEx itself, without a prefix and one whole line at a time: their stdout to its stdout and their stderr to its stderr. For DeployEx in a container, where the logs are collected from the output of the main process. The files and the logs of the dashboard stay as they are

#### Crash Dumps

Every monitored application instance is started with `ERL_CRASH_DUMP` pointed at `#{var_path}/crash_dumps/<sname>.dump`. Without it a crash dump goes to the working directory of the process, which in a container is not writable, and is lost.

- **One file per instance.** The file is named by the `sname`, so the dump of one instance never overwrites the dump of another. An instance that crashes again keeps its `sname` and overwrites its own dump: of a crash loop, only the last dump stays.
- **Three dumps per application.** A full deployment starts a new `sname` and leaves the dump of the previous one where it is. At every start of an instance DeployEx removes the dumps of its application except the most recent ones: three, or the `keep` of its `crash_dump` section. Copy a dump elsewhere to keep it for longer.
- **Size.** A dump is about as large as what the node held when it crashed, and the node is only restarted once it is written. `var_path` needs room for `keep` of them per application, next to the releases it already holds.
- **Reading one.** The Crashdump page of Observer Web, under its "More" menu in the dashboard, lists the dumps of this directory and loads the one you pick. Only an admin reaches that page. `kubectl cp` gets a dump out of a container, and the same page opens a file through its upload.
- **A dump holds secrets.** Everything the application had in memory is in it: its secret key, the database URL with its password, tokens, the data of its users. It is written with mode `640`, to a volume that survives a restart of the pod. Treat the directory, and a dump copied out of it, as you treat the secrets of the application.

An application that must not leave its memory on disk turns the dump off:

```yaml
applications:
  - name: "myphoenixapp"
    crash_dump:
      enabled: false
```

Its instances are then started with `ERL_CRASH_DUMP_SECONDS=0`, and the VM writes no dump at all when it crashes. Dumps written before stay in the directory until they are removed by hand.

`ERL_CRASH_DUMP` is read when the OS process of the application boots. Every start by DeployEx, a restart after a crash included, is a new OS process and gets it. The same goes for a change of `crash_dump`: an instance keeps what it was started with across a hot upgrade, until its next full deployment or restart.

DeployEx writes its own crash dump to the same directory, as `deployex.dump`. That path is not set by DeployEx, which would be too late for its own VM, but by what starts it: the installer puts `ERL_CRASH_DUMP` in the systemd service, under the `var_path` of the YAML, and the entrypoint of the container image sets it under `/var/lib/deployex`, unless the container was given a value of its own. A DeployEx that crashes again overwrites the file, and it is never removed for you. It shows on the Crashdump page with the others, and it holds what DeployEx had in memory: its own secrets and what it knows of its applications. A service installed by an earlier installer gets the path at its next installation, not at a hot upgrade of DeployEx.

### How Runtime Upgrades Work

1. **Automatic Detection** - DeployEx periodically checks the YAML file for changes using checksum comparison
2. **Validation** - Changes are validated to ensure only upgradable fields are modified
3. **UI Approval** - Detected changes appear in the UI for review and approval
4. **Application** - Approved changes are applied based on their upgrade type

### Runtime Upgrade Types

Each configuration change is classified by its application method:

| Type | Description | Service Impact |
|------|-------------|----------------|
| **immediate** | Applied instantly | No interruption |
| **next_deploy** | Applied during next deployment | Minimal interruption |
| **full_deploy** | Requires full redeployment | Service interruption |

> **Note:** When `full_deploy` changes are combined with other types, they are applied last after all other changes.

### Configuration Upgrade Examples

#### Example 1: Adjusting Monitoring Thresholds (Immediate)

```yaml
# Original configuration
monitoring:
  - type: "memory"
    enable_restart: true
    warning_threshold_percent: 75
    restart_threshold_percent: 90

# Updated configuration - applied immediately at runtime
monitoring:
  - type: "memory"
    enable_restart: true
    warning_threshold_percent: 80  # ✓ Increased threshold
    restart_threshold_percent: 95  # ✓ Increased threshold
```

#### Example 2: Scaling Application Replicas (Next Deploy)

```yaml
applications:
  - name: "myphoenixapp"
    language: "elixir"
    replicas: 3  # Changed from 2 to 3
    # Applied during next deployment cycle
```

#### Example 3: Updating Retention Policies (Immediate)

```yaml
# Original
metrics_retention_time_ms: 3600000  # 1 hour
logs_retention_time_ms: 3600000     # 1 hour

# Updated - applied immediately at runtime
metrics_retention_time_ms: 7200000  # ✓ 2 hours
logs_retention_time_ms: 10800000    # ✓ 3 hours
```

#### Example 4: Granting Access to a New User (Immediate)

```yaml
auth:
  provider: "github"
  client_id: "Ov23liExample"
  redirect_uri: "https://deployex.example.com/auth/github/callback"
  allowed_emails:
    - "alice@example.com"
    - "bob@example.com"   # ✓ Can sign in once the change is applied
```

#### Example 5: Mixed Changes (Various Types)

```yaml
# Immediate changes
logs_retention_time_ms: 7200000

# Next deploy changes
applications:
  - name: "myphoenixapp"
    replicas: 3
    env:
      - key: NEW_FEATURE_FLAG
        value: true

# Full deploy required
port: 5003  # Changing DeployEx port requires restart
```