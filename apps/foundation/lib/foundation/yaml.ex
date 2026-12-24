defmodule Foundation.Yaml do
  @moduledoc """
  Parses and validates Deployex YAML configuration files.

  Provides structured access to deployment configuration including applications,
  monitoring settings, release adapters, and environment variables.

  The configuration is loaded from a YAML file specified by the
  `DEPLOYEX_CONFIG_YAML_PATH` environment variable.
  """

  require Logger

  @default_metrics_retention_time_ms :timer.hours(1)
  @default_logs_retention_time_ms :timer.hours(1)
  @default_releases_retention 2
  @min_releases_retention 2
  @default_replicas 3
  @default_language "elixir"
  @default_deploy_rollback_timeout_ms :timer.minutes(10)
  @default_deploy_schedule_interval_ms :timer.seconds(5)
  @default_shutdown_timeout_ms :timer.seconds(5)
  @default_install_path "/opt/deployex"
  @default_var_path "/var/lib/deployex"
  @default_log_path "/var/log/deployex"
  @default_monitored_app_log_path "/var/log/monitored-apps"
  @default_monitoring_enable_restart true
  @default_monitoring_warning_threshold_percent 75
  @default_monitoring_restart_threshold_percent 90
  @default_certificate_renew_before_days 30
  @default_certificate_check_interval_ms 86_400_000
  @default_certificate_dns_propagation_timeout_ms 120_000
  @default_certificate_dns_check_interval_ms 5_000
  @default_certificate_acme_client_url "https://acme-v02.api.letsencrypt.org/directory"
  @default_certificate_acme_key_size 2048
  @default_certificate_acme_propagation_timeout_ms 120_000
  @default_certificate_acme_check_interval_ms 2_000
  @default_certificate_dns_ttl 1
  @default_self_upgrade_enabled false
  @default_self_upgrade_interval_ms 60_000
  @default_self_upgrade_source "local"
  @default_self_upgrade_installer_script "/home/root/deployex.sh"

  defmodule Monitoring do
    @moduledoc """
    Provides structure to define monitoring feature
    """

    defstruct [
      :enable_restart,
      :warning_threshold_percent,
      :restart_threshold_percent
    ]

    @type t :: %__MODULE__{
            enable_restart: boolean(),
            warning_threshold_percent: non_neg_integer(),
            restart_threshold_percent: non_neg_integer()
          }
  end

  defmodule Readiness do
    @moduledoc """
    Provides structure to define when a started application counts as ready

    With `:timeout` the OS process only has to stay up for `min_ready_ms`. With `:otp` the
    node must also answer over distribution with its boot status, unless `function` names an
    application-defined `Module.function/0` to call instead. With `:http` a request to
    `scheme://127.0.0.1:<port><path>` must answer with a 2xx status, where the port is looked up
    from the instance's ports by `port_key`, and `path` is validated to start with `/`.
    """

    @derive Jason.Encoder

    defstruct type: :otp,
              min_ready_ms: :timer.seconds(30),
              function: nil,
              scheme: "http",
              port_key: nil,
              path: nil

    @type t :: %__MODULE__{
            type: :timeout | :otp | :http,
            min_ready_ms: non_neg_integer(),
            function: {module(), atom(), 0} | nil,
            scheme: String.t(),
            port_key: String.t() | nil,
            path: String.t() | nil
          }
  end

  defmodule CrashDump do
    @moduledoc """
    Provides structure to define what happens to the crash dump of an application

    With `enabled`, an instance is started with `ERL_CRASH_DUMP` pointed at its own file
    under `var_path`, and the `keep` most recent dumps of the application stay there.
    Without it the instance is started with `ERL_CRASH_DUMP_SECONDS=0`, and its VM writes no
    dump at all: a dump holds everything the application had in memory, its secrets included.
    """

    @derive Jason.Encoder

    defstruct enabled: true,
              keep: 3

    @type t :: %__MODULE__{
            enabled: boolean(),
            keep: pos_integer()
          }
  end

  defmodule Liveness do
    @moduledoc """
    Provides structure to define a liveness probe, run after the application is ready

    Disabled by default, through a `nil` value on `Application.liveness`. With `:otp` the node
    must answer over distribution with its boot status, the same check readiness performs with no
    `function` configured. With `:http` a request to `scheme://127.0.0.1:<port><path>` must answer
    with a 2xx status, where the port is looked up from the instance's ports by `port_key`, the
    same request the `:http` readiness makes. The probe runs every `period_ms`, and
    `failure_threshold` failures in a row report the application.

    A liveness probe should not check external dependencies, that belongs in readiness, because
    the BEAM already restarts a crashed process on its own and restarting every replica during a
    shared dependency outage makes the outage worse.
    """

    @derive Jason.Encoder

    defstruct type: :otp,
              period_ms: :timer.seconds(10),
              failure_threshold: 3,
              enable_restart: false,
              scheme: "http",
              port_key: nil,
              path: nil

    @type t :: %__MODULE__{
            type: :otp | :http,
            period_ms: pos_integer(),
            failure_threshold: pos_integer(),
            enable_restart: boolean(),
            scheme: String.t(),
            port_key: String.t() | nil,
            path: String.t() | nil
          }
  end

  defmodule Ports do
    @moduledoc """
    Provides structure to define Ports feature
    """

    defstruct [:key, :base]

    @type t :: %__MODULE__{
            key: String.t(),
            base: non_neg_integer()
          }
  end

  defmodule Certificate do
    @moduledoc """
    Provides structure to define Certificate feature
    """

    defmodule DnsOptions do
      @moduledoc "DNS provider options for certificate configuration."
      defstruct [:ttl, :zone, :api_token]

      @type t :: %__MODULE__{
              ttl: non_neg_integer() | nil,
              zone: String.t() | nil,
              api_token: String.t() | nil
            }
    end

    defmodule AcmeOptions do
      @moduledoc "ACME client options for certificate provisioning."
      defstruct [:contact_email, :url, :key_size, :propagation_timeout_ms, :check_interval_ms]

      @type t :: %__MODULE__{
              contact_email: String.t() | nil,
              url: String.t() | nil,
              key_size: non_neg_integer() | nil,
              propagation_timeout_ms: non_neg_integer() | nil,
              check_interval_ms: non_neg_integer() | nil
            }
    end

    defmodule ImporterOptions do
      @moduledoc "Options for importing externally managed certificates."
      defstruct [:certificate_arn]

      @type t :: %__MODULE__{
              certificate_arn: String.t() | nil
            }
    end

    defmodule StorageOptions do
      @moduledoc """
      Where a renewed certificate is written on the instance.

      Both paths are optional and independent, so a deployment that only needs the
      certificate does not have to write the private key next to it.
      """
      defstruct [:certificate_path, :private_key_path]

      @type t :: %__MODULE__{
              certificate_path: String.t() | nil,
              private_key_path: String.t() | nil
            }
    end

    defstruct [
      :type,
      :domains,
      :certificate_check_interval_ms,
      :dns_propagation_timeout_ms,
      :dns_check_interval_ms,
      :renew_before_days,
      :dns_provider,
      :dns_options,
      :acme_provider,
      :acme_options,
      :importer,
      :importer_options,
      :storage_options
    ]

    @type t :: %__MODULE__{
            type: atom(),
            domains: [String.t()],
            certificate_check_interval_ms: non_neg_integer() | nil,
            dns_propagation_timeout_ms: non_neg_integer() | nil,
            dns_check_interval_ms: non_neg_integer() | nil,
            renew_before_days: non_neg_integer() | nil,
            dns_provider: atom() | nil,
            dns_options: __MODULE__.DnsOptions.t() | nil,
            acme_provider: atom() | nil,
            acme_options: __MODULE__.AcmeOptions.t() | nil,
            importer: atom() | nil,
            importer_options: __MODULE__.ImporterOptions.t() | nil,
            storage_options: __MODULE__.StorageOptions.t() | nil
          }
  end

  defmodule Notification do
    @moduledoc """
    Configuration for a single notification channel.

    Each entry in the top-level `notifications:` YAML list is parsed into one of
    these structs and stored in the `:foundation` application environment under
    the `:notifications` key.

    ## Fields

    - `:adapter`  — the module that handles delivery (e.g. `Foundation.Notifications.Webhook`)
    - `:url`      — destination URL; required for `webhook` and `slack`, optional for `pagerduty`
                    (which defaults to the standard Events API endpoint)
    - `:enabled`  — set to `false` to silence a channel without removing it; defaults to `true`
    - `:events`   — list of events this channel subscribes to; use `"all"` as the sole entry to
                    subscribe to every supported event (empty list = no deliveries)
    - `:options`  — adapter-specific key/value pairs parsed directly from the YAML `options:` map

    ## Adapter-specific options

    | Adapter     | Key             | Required | Description                              |
    |-------------|-----------------|----------|------------------------------------------|
    | `pagerduty` | `routing_key`   | yes      | PagerDuty integration / routing key      |
    | `slack`     | `username`      | no       | Bot display name (default: `"DeployEx"`) |
    | `slack`     | `icon_emoji`    | no       | Bot emoji icon (default: `":robot_face:"`) |
    """

    defmodule Options do
      @moduledoc "Options for notification configuration."
      defstruct [:routing_key, :username, :icon_emoji]

      @type t :: %__MODULE__{
              routing_key: String.t() | nil,
              username: String.t() | nil,
              icon_emoji: String.t() | nil
            }
    end

    defstruct [:adapter, :url, :enabled, :events, options: %{}]

    @type t :: %__MODULE__{
            adapter: module(),
            url: String.t() | nil,
            enabled: boolean(),
            events: [atom()],
            options: __MODULE__.Options.t() | nil
          }
  end

  defmodule SelfUpgrade do
    @moduledoc """
    Provides structure to define the SelfUpgrade feature
    """

    defstruct enabled: false,
              interval_ms: 60_000,
              source: "local",
              dist_base_url: nil,
              installer_script: "/home/root/deployex.sh"

    @type t :: %__MODULE__{
            enabled: boolean(),
            interval_ms: non_neg_integer(),
            source: String.t(),
            dist_base_url: String.t() | nil,
            installer_script: String.t()
          }
  end

  defmodule Secrets do
    @moduledoc """
    Where the secrets of a monitored application come from.

    DeployEx reads the item at `path` with `adapter` every time it starts the application and
    passes each of its fields to it as an environment variable.
    """

    defstruct [:adapter, :path]

    @type t :: %__MODULE__{
            adapter: module(),
            path: String.t()
          }
  end

  defmodule Oban do
    @moduledoc """
    How DeployEx reaches the database that holds the Oban jobs of a monitored application,
    to show them in the Oban page of the dashboard.

    The address is not written here: `database_url_env` names the environment variable
    that holds it, read from the secrets of the application, then from its `env`, then from
    the environment of DeployEx.
    """

    defstruct database_url_env: "DATABASE_URL",
              ssl: false,
              cacertfile: nil,
              pool_size: 2,
              prefix: "public"

    @type t :: %__MODULE__{
            database_url_env: String.t(),
            ssl: boolean(),
            cacertfile: String.t() | nil,
            pool_size: pos_integer(),
            prefix: String.t()
          }
  end

  defmodule Application do
    @moduledoc """
    Provides structure to define Application feature

    `non_beam_distribution_env` is unrelated to `otp_distribution_supported?/0` on the
    application's `Foundation.Language.Adapter`: that flag is about DeployEx's own use of
    OTP distribution against the application (readiness, RPC, hot upgrade) and stays
    `false` for a language with no BEAM node. `non_beam_distribution_env` only asks the
    adapter to export the same `RELEASE_COOKIE`/`RELEASE_NODE` a BEAM release gets, as
    plain env vars, for an application that wants to join the cluster itself - see
    `Foundation.Language.Rust` for where it is actually read. Rejected at load time for a
    language that already has a BEAM node of its own (elixir, erlang, gleam), which gets
    those env vars unconditionally and reads neither - see `check_non_beam_distribution_env/2`.
    """

    defstruct [
      :name,
      :language,
      :replicas,
      :deploy_rollback_timeout_ms,
      :deploy_schedule_interval_ms,
      :shutdown_timeout_ms,
      :replica_ports,
      :env,
      :monitoring,
      :certificates,
      :secrets,
      :release_public_key,
      readiness: %Foundation.Yaml.Readiness{},
      crash_dump: %Foundation.Yaml.CrashDump{},
      liveness: nil,
      oban: nil,
      non_beam_distribution_env: false
    ]

    @type t :: %__MODULE__{
            name: atom(),
            language: String.t(),
            replicas: non_neg_integer(),
            deploy_rollback_timeout_ms: non_neg_integer() | nil,
            deploy_schedule_interval_ms: non_neg_integer() | nil,
            shutdown_timeout_ms: non_neg_integer() | nil,
            replica_ports: [Foundation.Yaml.Ports.t()],
            env: [String.t()],
            monitoring: [{atom(), Foundation.Yaml.Monitoring.t()}],
            certificates: [Foundation.Yaml.Certificate.t()],
            secrets: Foundation.Yaml.Secrets.t() | nil,
            readiness: Foundation.Yaml.Readiness.t(),
            crash_dump: Foundation.Yaml.CrashDump.t(),
            liveness: Foundation.Yaml.Liveness.t() | nil,
            oban: Foundation.Yaml.Oban.t() | nil,
            release_public_key: [binary()] | nil,
            non_beam_distribution_env: boolean()
          }
  end

  defmodule Auth do
    @moduledoc """
    OAuth access configuration: it gates access, and no users are stored.

    The `client_secret` is not here. It is a secret, fetched through the secrets
    provider. A missing `auth:` section leaves OAuth off.
    """

    defstruct [
      :provider,
      :client_id,
      :redirect_uri,
      :team_domain,
      :audience,
      allowlist: %{emails: [], domains: []}
    ]

    @type t :: %__MODULE__{
            provider: module(),
            client_id: String.t() | nil,
            redirect_uri: String.t() | nil,
            team_domain: String.t() | nil,
            audience: String.t() | nil,
            allowlist: %{
              required(:emails) => [String.t()],
              required(:domains) => [String.t()],
              optional(:read_only_emails) => [String.t()],
              optional(:read_only_domains) => [String.t()],
              optional(:admin_groups) => [String.t()],
              optional(:read_only_groups) => [String.t()]
            }
          }
  end

  defmodule AgentApi do
    @moduledoc """
    The agent API: an HTTP and Channels endpoint on its own port, off by default.

    The tokens are not here. They are a secret, `DEPLOYEX_API_TOKENS`, fetched
    through the secrets provider. With `certfile` and `keyfile` the port serves HTTPS.
    """

    defstruct enabled: false, port: 5002, certfile: nil, keyfile: nil

    @type t :: %__MODULE__{
            enabled: boolean(),
            port: non_neg_integer(),
            certfile: String.t() | nil,
            keyfile: String.t() | nil
          }
  end

  defstruct account_name: nil,
            hostname: nil,
            port: nil,
            scheme: nil,
            check_origin: nil,
            release_adapter: nil,
            release_bucket: nil,
            secrets_adapter: nil,
            secrets_path: nil,
            google_credentials: nil,
            aws_region: nil,
            azure_storage_account: nil,
            azure_storage_account_key_path: nil,
            version: nil,
            otp_version: nil,
            otp_tls_certificates: nil,
            os_target: nil,
            enable_release_check: nil,
            config_auto_apply: false,
            log_format: "text",
            peers_dns_query: nil,
            install_path: nil,
            log_path: nil,
            monitored_app_log_path: nil,
            monitored_app_log_stdout: false,
            var_path: nil,
            metrics_retention_time_ms: nil,
            logs_retention_time_ms: nil,
            releases_retention: nil,
            monitoring: [],
            applications: [],
            notifications: [],
            self_upgrade: nil,
            auth: nil,
            agent_api: nil,
            strict_readiness: false,
            config_checksum: nil

  @type t :: %__MODULE__{
          account_name: String.t() | nil,
          hostname: String.t() | nil,
          port: non_neg_integer() | nil,
          scheme: String.t() | nil,
          check_origin: boolean() | [String.t()] | nil,
          release_adapter: atom() | nil,
          release_bucket: String.t() | nil,
          secrets_adapter: atom() | nil,
          secrets_path: String.t() | nil,
          google_credentials: String.t() | nil,
          aws_region: String.t() | nil,
          azure_storage_account: String.t() | nil,
          azure_storage_account_key_path: String.t() | nil,
          version: String.t() | nil,
          otp_version: non_neg_integer() | nil,
          otp_tls_certificates: String.t() | nil,
          os_target: String.t() | nil,
          enable_release_check: boolean() | nil,
          config_auto_apply: boolean(),
          log_format: String.t(),
          peers_dns_query: String.t() | nil,
          install_path: String.t() | nil,
          var_path: String.t() | nil,
          log_path: String.t() | nil,
          monitored_app_log_path: String.t() | nil,
          monitored_app_log_stdout: boolean(),
          metrics_retention_time_ms: non_neg_integer() | nil,
          logs_retention_time_ms: non_neg_integer() | nil,
          releases_retention: non_neg_integer() | nil,
          monitoring: [{atom(), Foundation.Yaml.Monitoring.t()}] | [],
          applications: [Foundation.Yaml.Application.t()] | [],
          notifications: [Foundation.Yaml.Notification.t()] | [],
          self_upgrade: Foundation.Yaml.SelfUpgrade.t() | nil,
          auth: Foundation.Yaml.Auth.t() | nil,
          agent_api: Foundation.Yaml.AgentApi.t() | nil,
          strict_readiness: boolean(),
          # Checksum of the YAML configuration file content.
          # Used internally to detect configuration changes and trigger dynamic reloads.
          # This value is computed from the file contents, not the file metadata.
          config_checksum: String.t() | nil
        }

  ### ==========================================================================
  ### Public functions
  ### ==========================================================================

  @doc """
  Loads and parses the Deployex YAML configuration file.

  Reads the YAML configuration file from the path specified in the 
  `DEPLOYEX_CONFIG_YAML_PATH` environment variable and parses it into 
  a structured `Foundation.Yaml` struct with all nested configurations.

  When an existing configuration is provided, the function first checks if 
  the file has changed by comparing checksums. If unchanged, returns the 
  existing configuration without reparsing.

  The configuration file path is read from an environment variable rather 
  than application config to ensure it can be loaded during the config 
  provider phase, before the application configuration is fully available.

  ## Parameters

    * `existing_config` - Optional. Previously loaded configuration to check against.

  ## Returns

    * `{:ok, %Foundation.Yaml{}}` - Successfully loaded and parsed configuration
    * `{:error, :unchanged}` - Configuration file hasn't changed (when existing_config provided)
    * `{:error, reason}` - Failed to read or parse the YAML file

  ## Examples

      # Initial load
      iex> Foundation.Yaml.load()
      {:ok, %Foundation.Yaml{account_name: "prod", config_checksum: "abc123...", ...}}

      # Reload with checksum check
      iex> {:ok, config} = Foundation.Yaml.load()
      iex> Foundation.Yaml.load(config)
      {:error, :unchanged}

      # After file changes
      iex> Foundation.Yaml.load(config)
      {:ok, %Foundation.Yaml{account_name: "prod", config_checksum: "def456...", ...}}

  ## Environment Variables

    * `DEPLOYEX_CONFIG_YAML_PATH` - Required. Full path to the Deployex YAML configuration file.

  """
  @spec load(existing_config :: t() | nil) :: {:ok, t()} | {:error, any()}
  def load(existing_config \\ nil) do
    # NOTE: The configuration path is read from an environment variable instead of
    # application config because this function must be callable during the config
    # provider initialization phase, before Application.get_env/2 is available.
    yaml_path = System.get_env("DEPLOYEX_CONFIG_YAML_PATH")

    if yaml_path do
      # NOTE: Required because it runs on configuration provider
      {:ok, _} = Elixir.Application.ensure_all_started(:yaml_elixir)

      with {:ok, content} <- File.read(yaml_path),
           needs_reload? <- new_config?(existing_config, content) do
        maybe_parse(needs_reload?, content)
      end
    else
      {:error, :not_found}
    end
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp new_config?(nil, _content), do: true

  defp new_config?(%__MODULE__{config_checksum: old_checksum}, content) do
    new_checksum = compute_checksum(content)

    if old_checksum == new_checksum, do: false, else: true
  end

  defp maybe_parse(false, _content), do: {:error, :unchanged}

  defp maybe_parse(true, content) do
    checksum = compute_checksum(content)

    with {:ok, data} <- YamlElixir.read_from_string(content) do
      {:ok, parse(data, checksum)}
    end
  end

  defp compute_checksum(content) do
    :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)
  end

  defp parse(data, checksum) do
    strict_readiness = parse_strict_readiness(data["strict_readiness"])

    %__MODULE__{
      account_name: parse_account_name(data["account_name"]),
      hostname: data["hostname"],
      port: data["port"],
      scheme: parse_scheme(data["scheme"]),
      check_origin: parse_check_origin(data["check_origin"]),
      release_adapter: release_adapter(data["release_adapter"]),
      release_bucket: data["release_bucket"],
      secrets_adapter: secrets_adapter(data["secrets_adapter"]),
      secrets_path: data["secrets_path"],
      google_credentials: data["google_credentials"],
      aws_region: data["aws_region"],
      azure_storage_account: data["azure_storage_account"],
      azure_storage_account_key_path: data["azure_storage_account_key_path"],
      version: data["version"],
      otp_version: data["otp_version"],
      otp_tls_certificates: data["otp_tls_certificates"],
      os_target: data["os_target"],
      enable_release_check: parse_enable_release_check(data["enable_release_check"]),
      config_auto_apply: parse_config_auto_apply(data["config_auto_apply"]),
      log_format: parse_log_format(data["log_format"]),
      peers_dns_query: parse_peers_dns_query(data["peers_dns_query"]),
      install_path: data["install_path"] || @default_install_path,
      var_path: data["var_path"] || @default_var_path,
      log_path: data["log_path"] || @default_log_path,
      monitored_app_log_path: data["monitored_app_log_path"] || @default_monitored_app_log_path,
      monitored_app_log_stdout: parse_monitored_app_log_stdout(data["monitored_app_log_stdout"]),
      metrics_retention_time_ms:
        data["metrics_retention_time_ms"] || @default_metrics_retention_time_ms,
      logs_retention_time_ms: data["logs_retention_time_ms"] || @default_logs_retention_time_ms,
      releases_retention: parse_releases_retention(data["releases_retention"]),
      monitoring: parse_monitoring_list(data["monitoring"], &parse_deployex_monitoring_type/1),
      applications: parse_applications(data["applications"], strict_readiness),
      notifications: parse_notifications(data["notifications"]),
      self_upgrade: parse_self_upgrade(data["self_upgrade"]),
      auth: parse_auth(data["auth"]),
      agent_api: parse_agent_api(data["agent_api"]),
      strict_readiness: strict_readiness,
      config_checksum: checksum
    }
  end

  # Every release adapter (Local, S3, GcpStorage, AzureStorage) reads this back from
  # Application.get_env(:foundation, :env) to build its storage path. Left blank, each
  # adapter looks up a path that is never there, Release.download_version_map/1 gets
  # {:error, :enoent} forever, and no version ever deploys - silently, with no crash.
  defp parse_account_name(name) do
    if blank?(name) do
      raise "account_name is required and must not be blank"
    end

    name
  end

  # A missing value stays nil so the config provider keeps the release config.
  defp parse_scheme(nil), do: nil
  defp parse_scheme(scheme) when scheme in ["http", "https"], do: scheme

  defp parse_scheme(scheme),
    do: raise("Scheme #{inspect(scheme)} not supported, expected http or https")

  # Validated at load, because Phoenix only raises on the first socket handshake.
  defp parse_check_origin(nil), do: nil
  defp parse_check_origin(value) when is_boolean(value), do: value

  defp parse_check_origin([_ | _] = origins) do
    Enum.each(origins, fn origin ->
      unless is_binary(origin) and is_binary(URI.parse(origin).host) do
        raise "check_origin #{inspect(origin)} not supported, expected an origin with a host, " <>
                "e.g. \"//deployex.example.com\""
      end
    end)

    origins
  end

  defp parse_check_origin(value),
    do:
      raise(
        "check_origin #{inspect(value)} not supported, expected true, false or a list of origins"
      )

  defp parse_auth(nil), do: nil

  defp parse_auth(data) do
    data |> build_auth() |> validate_auth()
  end

  # Cloudflare Access is not safe without both: any team, or any application of the team.
  # A blank value is caught here too, so it fails loudly at load instead of silently
  # leaving CloudflareAccess.configured?/0 to disable sign-in with no warning
  defp validate_auth(%Foundation.Yaml.Auth{provider: DeployexWeb.OAuth.CloudflareAccess} = auth) do
    if blank?(auth.team_domain) or blank?(auth.audience) do
      raise "auth provider cloudflare_access needs team_domain and audience"
    end

    auth
  end

  defp validate_auth(auth), do: auth

  defp blank?(value), do: is_nil(value) or String.trim(value) == ""

  defp build_auth(data) do
    %Foundation.Yaml.Auth{
      provider: parse_auth_provider(data["provider"]),
      client_id: data["client_id"],
      redirect_uri: data["redirect_uri"],
      team_domain: parse_auth_string("team_domain", data["team_domain"]),
      audience: parse_auth_string("audience", data["audience"]),
      allowlist:
        %{
          emails: parse_auth_list("allowed_emails", data["allowed_emails"]),
          domains: parse_auth_list("allowed_domains", data["allowed_domains"])
        }
        |> put_auth_list(:read_only_emails, "read_only_emails", data["read_only_emails"])
        |> put_auth_list(:read_only_domains, "read_only_domains", data["read_only_domains"])
        |> put_auth_list(:admin_groups, "admin_groups", data["admin_groups"])
        |> put_auth_list(:read_only_groups, "read_only_groups", data["read_only_groups"])
    }
  end

  # Who signs in with read-only access. The key is only there when the YAML has it
  defp put_auth_list(allowlist, key, name, value) do
    case parse_auth_list(name, value) do
      [] -> allowlist
      list -> Map.put(allowlist, key, list)
    end
  end

  defp parse_auth_provider(nil), do: DeployexWeb.OAuth.Provider.GitHub

  defp parse_auth_provider(provider) do
    case provider |> to_string() |> String.downcase() do
      "github" -> DeployexWeb.OAuth.Provider.GitHub
      "cloudflare_access" -> DeployexWeb.OAuth.CloudflareAccess
      _other -> raise("Auth provider #{provider} not supported")
    end
  end

  defp parse_auth_string(_key, nil), do: nil
  defp parse_auth_string(_key, value) when is_binary(value), do: value

  defp parse_auth_string(key, value),
    do: raise("auth #{key} #{inspect(value)} not supported, expected a string")

  # Validated at load, because a wrong type only fails at the first sign-in
  defp parse_auth_list(_key, nil), do: []

  defp parse_auth_list(key, value) do
    if is_list(value) and Enum.all?(value, &is_binary/1),
      do: value,
      else: raise("auth #{key} #{inspect(value)} not supported, expected a list of strings")
  end

  defp parse_agent_api(nil), do: %Foundation.Yaml.AgentApi{}

  defp parse_agent_api(data) when is_map(data) do
    %Foundation.Yaml.AgentApi{
      enabled: parse_agent_api_enabled(data["enabled"]),
      port: parse_agent_api_port(data["port"]),
      certfile: data["certfile"],
      keyfile: data["keyfile"]
    }
    |> validate_agent_api_tls()
  end

  defp parse_agent_api(data),
    do:
      raise("agent_api #{inspect(data)} not supported, expected a section with enabled and port")

  # An empty value keeps the default, as a missing key does
  defp parse_agent_api_enabled(nil), do: %Foundation.Yaml.AgentApi{}.enabled
  defp parse_agent_api_enabled(value) when is_boolean(value), do: value

  defp parse_agent_api_enabled(value),
    do: raise("agent_api enabled #{inspect(value)} not supported, expected true or false")

  defp parse_agent_api_port(nil), do: %Foundation.Yaml.AgentApi{}.port
  defp parse_agent_api_port(port) when is_integer(port) and port in 1..65_535, do: port

  defp parse_agent_api_port(port),
    do: raise("agent_api port #{inspect(port)} not supported, expected a port number")

  # A half TLS config would start a plain HTTP listener the operator did not ask for
  defp validate_agent_api_tls(%{certfile: nil, keyfile: nil} = agent_api), do: agent_api

  defp validate_agent_api_tls(%{certfile: certfile, keyfile: keyfile} = agent_api)
       when is_binary(certfile) and is_binary(keyfile),
       do: agent_api

  defp validate_agent_api_tls(_agent_api),
    do: raise("agent_api certfile and keyfile not supported, expected both paths or neither")

  defp secrets_adapter("aws"), do: Foundation.ConfigProvider.Secrets.Aws
  defp secrets_adapter("gcp"), do: Foundation.ConfigProvider.Secrets.Gcp
  defp secrets_adapter("env"), do: Foundation.ConfigProvider.Secrets.Env
  defp secrets_adapter("directory"), do: Foundation.ConfigProvider.Secrets.Directory

  defp secrets_adapter("1password-connect"),
    do: Foundation.ConfigProvider.Secrets.OnePasswordConnect

  defp secrets_adapter("1password-cli"), do: Foundation.ConfigProvider.Secrets.OnePasswordCli
  defp secrets_adapter(adapter), do: raise("Secret #{adapter} not supported")

  defp release_adapter("s3"), do: Deployer.Release.S3
  defp release_adapter("gcp-storage"), do: Deployer.Release.GcpStorage
  defp release_adapter("azure-storage"), do: Deployer.Release.AzureStorage
  defp release_adapter("local"), do: Deployer.Release.Local
  defp release_adapter(adapter), do: raise("Release #{adapter} not supported")

  defp parse_monitoring_list(nil, _parse_type), do: []

  defp parse_monitoring_list(monitoring_list, parse_type) do
    Enum.map(monitoring_list, &parse_monitoring(&1, parse_type))
  end

  defp parse_monitoring(data, parse_type) do
    {parse_type.(data["type"]),
     %Foundation.Yaml.Monitoring{
       enable_restart: parse_enable_restart(data["enable_restart"]),
       warning_threshold_percent:
         data["warning_threshold_percent"] || @default_monitoring_warning_threshold_percent,
       restart_threshold_percent:
         data["restart_threshold_percent"] || @default_monitoring_restart_threshold_percent
     }}
  end

  # NOTE: memory only means something for DeployEx, where it tracks the host memory. Applications
  #       report the memory allocated by their Beam VM, a value with no limit to compare against
  defp parse_deployex_monitoring_type("memory"), do: :memory

  defp parse_deployex_monitoring_type(type),
    do: parse_beam_monitoring_type(type, "memory, atom, process or port")

  defp parse_application_monitoring_type(type),
    do: parse_beam_monitoring_type(type, "atom, process or port")

  defp parse_beam_monitoring_type("atom", _supported), do: :atom
  defp parse_beam_monitoring_type("process", _supported), do: :process
  defp parse_beam_monitoring_type("port", _supported), do: :port

  defp parse_beam_monitoring_type(type, supported),
    do: raise("Monitoring type #{type} not supported, expected one of: #{supported}")

  # NOTE: enable_restart is a boolean, || would promote an explicit false to the default
  defp parse_enable_restart(nil), do: @default_monitoring_enable_restart
  defp parse_enable_restart(enable_restart), do: enable_restart

  # A missing value is off: the applications write to their files only.
  defp parse_monitored_app_log_stdout(nil), do: false
  defp parse_monitored_app_log_stdout(value) when is_boolean(value), do: value

  defp parse_monitored_app_log_stdout(value),
    do: raise("monitored_app_log_stdout #{inspect(value)} not supported, expected true or false")

  # A missing value is text, the format DeployEx has without the option.
  defp parse_log_format(nil), do: "text"

  defp parse_log_format(format) do
    if format in Foundation.LogFormat.formats() do
      format
    else
      raise "log_format #{inspect(format)} not supported, expected one of: " <>
              Enum.join(Foundation.LogFormat.formats(), ", ")
    end
  end

  # A missing value is nil: this DeployEx does not look for others.
  defp parse_peers_dns_query(nil), do: nil
  defp parse_peers_dns_query(query) when is_binary(query) and query != "", do: query

  defp parse_peers_dns_query(query),
    do: raise("peers_dns_query #{inspect(query)} not supported, expected a DNS name")

  # A missing value is false: a change of this file waits to be applied from the dashboard
  defp parse_config_auto_apply(nil), do: false
  defp parse_config_auto_apply(value) when is_boolean(value), do: value

  defp parse_config_auto_apply(value),
    do: raise("config_auto_apply #{inspect(value)} not supported, expected true or false")

  # A missing value is false: an application with replica_ports and no explicit readiness
  # keeps defaulting to the otp boot check, same as today, see check_strict_readiness/4
  defp parse_strict_readiness(nil), do: false
  defp parse_strict_readiness(value) when is_boolean(value), do: value

  defp parse_strict_readiness(value),
    do: raise("strict_readiness #{inspect(value)} not supported, expected true or false")

  # A missing value stays nil so the config provider keeps the release config.
  defp parse_enable_release_check(nil), do: nil
  defp parse_enable_release_check(value) when is_boolean(value), do: value

  defp parse_enable_release_check(value),
    do: raise("enable_release_check #{inspect(value)} not supported, expected true or false")

  # The floor keeps the current and previous release, which a hot upgrade needs on disk
  defp parse_releases_retention(nil), do: @default_releases_retention

  defp parse_releases_retention(value) when is_integer(value),
    do: max(value, @min_releases_retention)

  defp parse_releases_retention(_value), do: @default_releases_retention

  defp parse_applications(nil, _strict_readiness), do: []

  defp parse_applications(apps, strict_readiness) do
    Enum.map(apps, &parse_application(&1, strict_readiness))
  end

  # How long an application has to stop by itself before it is killed
  defp parse_shutdown_timeout_ms(nil), do: @default_shutdown_timeout_ms
  defp parse_shutdown_timeout_ms(value) when is_integer(value) and value >= 0, do: value

  defp parse_shutdown_timeout_ms(value) do
    raise "shutdown_timeout_ms #{inspect(value)} not supported, expected milliseconds, 0 or more"
  end

  defp parse_application(data, strict_readiness) do
    replica_ports = parse_ports(data["replica_ports"])

    %Foundation.Yaml.Application{
      name: data["name"],
      language: data["language"] || @default_language,
      replicas: data["replicas"] || @default_replicas,
      deploy_rollback_timeout_ms:
        data["deploy_rollback_timeout_ms"] || @default_deploy_rollback_timeout_ms,
      deploy_schedule_interval_ms:
        data["deploy_schedule_interval_ms"] || @default_deploy_schedule_interval_ms,
      shutdown_timeout_ms: parse_shutdown_timeout_ms(data["shutdown_timeout_ms"]),
      replica_ports: replica_ports,
      env: parse_env(data["env"]),
      monitoring: parse_monitoring_list(data["monitoring"], &parse_application_monitoring_type/1),
      certificates: parse_certificates(data["certificates"]),
      secrets: parse_application_secrets(data["secrets"]),
      readiness:
        data["readiness"]
        |> check_strict_readiness(data["name"], replica_ports, strict_readiness)
        |> default_readiness_without_otp(data["name"], data["language"] || @default_language)
        |> warn_if_readiness_unset(data["name"])
        |> parse_readiness()
        |> check_probe_port("readiness", data)
        |> check_readiness_function(data["language"] || @default_language)
        |> check_otp_probe("readiness", data["language"] || @default_language),
      crash_dump: parse_crash_dump(data["crash_dump"]),
      liveness:
        data["liveness"]
        |> parse_liveness()
        |> check_probe_port("liveness", data)
        |> check_otp_probe("liveness", data["language"] || @default_language),
      oban: parse_oban(data["oban"]),
      release_public_key: parse_release_public_key(data["release_public_key"]),
      non_beam_distribution_env: parse_non_beam_distribution_env(data)
    }
  end

  defp parse_non_beam_distribution_env(data) do
    data["non_beam_distribution_env"]
    |> then(&(&1 == true))
    |> check_non_beam_distribution_env(data["language"] || @default_language)
  end

  # Rejected at load time for a language that already has a BEAM node of its own: it would
  # get RELEASE_COOKIE/RELEASE_NODE and join OTP distribution unconditionally either way, and
  # none of elixir/erlang/gleam's start_command/3 clauses read this flag, so setting it would
  # be silently accepted and then do nothing - the same kind of mistake check_otp_probe/3
  # catches for readiness/liveness, just in the other direction. Also rejected for a non-BEAM
  # language whose start_command/3 does not read the flag either (see
  # Foundation.Language.Adapter.non_beam_distribution_env_supported?/0), for the same reason
  defp check_non_beam_distribution_env(true, language) do
    cond do
      not Foundation.Language.supported?(language) ->
        true

      Foundation.Language.adapter_for(language).otp_distribution_supported?() ->
        raise "non_beam_distribution_env not supported for language #{inspect(language)}, " <>
                "which already joins OTP distribution on its own and gets RELEASE_COOKIE/" <>
                "RELEASE_NODE unconditionally"

      not Foundation.Language.adapter_for(language).non_beam_distribution_env_supported?() ->
        raise "non_beam_distribution_env not supported for language #{inspect(language)} yet"

      true ->
        true
    end
  end

  defp check_non_beam_distribution_env(value, _language), do: value

  # Gates release signature/checksum verification for this application - absent, every
  # download of this application's current.json and release tarball is trusted exactly as
  # before. Set, both are checked, see Deployer.Release.
  #
  # One key, or a list of them: a release signed with any of them is accepted, so a key is
  # rotated by listing the new one next to the old one until every release is signed with
  # the new one. Each is the raw key in base64, or the PEM that openssl writes.
  defp parse_release_public_key(nil), do: nil

  defp parse_release_public_key(value) when is_binary(value),
    do: [decode_release_public_key(value)]

  defp parse_release_public_key([_ | _] = values),
    do: Enum.map(values, &decode_release_public_key/1)

  defp parse_release_public_key(value), do: raise_release_public_key(value)

  # The DER of an Ed25519 public key is this prefix and the 32 bytes of the key
  @ed25519_der_prefix <<0x30, 0x2A, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x03, 0x21, 0x00>>

  defp decode_release_public_key(value) when is_binary(value) do
    encoded =
      value
      |> String.split("\n", trim: true)
      |> Enum.reject(&String.starts_with?(&1, "-----"))
      |> Enum.map_join(&String.trim/1)

    case Base.decode64(encoded) do
      {:ok, <<key::binary-size(32)>>} -> key
      {:ok, <<@ed25519_der_prefix, key::binary-size(32)>>} -> key
      _ -> raise_release_public_key(value)
    end
  end

  defp decode_release_public_key(value), do: raise_release_public_key(value)

  defp raise_release_public_key(value) do
    raise "release_public_key #{inspect(value)} not supported, expected an Ed25519 public " <>
            "key, the 32 bytes in base64 or its PEM, or a list of them"
  end

  # With no readiness section, the default (type: :otp) only checks that the application
  # booted, not that it can actually answer a request - a release that boots but answers
  # every request with an error is promoted anyway, since nothing here catches that. Said
  # at every config load, which repeats at each periodic config check (every 30s by
  # default) while a change to the file is pending but not yet applied. Set an explicit
  # `readiness: {type: "otp"}` to keep the same check without the warning.
  # The default readiness asks the node of the application for its boot status. A language
  # that DeployEx runs as a plain OS process has no node to ask, so the default would never
  # pass and the version would be ghosted after deploy_rollback_timeout_ms with nothing to
  # say why. Its default is the timeout check, the only one that needs nothing from it
  defp default_readiness_without_otp(nil, name, language) do
    if otp_probe_supported?(language) do
      nil
    else
      label = if blank?(name), do: "an application with no name set", else: name

      Logger.warning(
        "#{label}: no readiness configured, defaulting to a timeout check - a #{language} " <>
          "application has no node to ask for its boot status, so it counts as ready once " <>
          "its process stays up, whether or not it serves. Set an http readiness to catch " <>
          "a release that starts and does not answer."
      )

      %{"type" => "timeout"}
    end
  end

  defp default_readiness_without_otp(data, _name, _language), do: data

  # An otp probe written for such a language is refused when the file is loaded, as a
  # readiness function is for a language that cannot run one
  defp check_otp_probe(%{type: :otp} = probe, section, language) do
    if otp_probe_supported?(language) do
      probe
    else
      expected = if section == "readiness", do: "http or timeout", else: "http"

      raise "#{section} type \"otp\" not supported for language #{inspect(language)}, " <>
              "which has no node to ask: expected #{expected}"
    end
  end

  defp check_otp_probe(probe, _section, _language), do: probe

  # A language DeployEx has no adapter for keeps the default as it is: nothing is started
  # for it, and the file still has to load
  defp otp_probe_supported?(language) do
    not Foundation.Language.supported?(language) or
      Foundation.Language.adapter_for(language).otp_distribution_supported?()
  end

  defp warn_if_readiness_unset(nil, name) do
    label = if blank?(name), do: "an application with no name set", else: name

    Logger.warning(
      "#{label}: no readiness configured, defaulting to an OTP boot check only - a release " <>
        "that boots but is otherwise broken (wrong port, every request failing, and the " <>
        "like) is not detected and gets promoted. Set a readiness section (http or an otp " <>
        "function) to catch that."
    )

    nil
  end

  defp warn_if_readiness_unset(data, _name), do: data

  # With strict_readiness on, an app that answers HTTP (replica_ports configured) must say
  # what counts as ready, instead of silently defaulting to an OTP boot check that cannot
  # tell a broken release from a working one. readiness: {type: otp} is still accepted -
  # it just has to be written, not left absent. Takes the already-parsed replica_ports
  # (not the raw YAML value) so "configured" means the same thing here as it does for the
  # replica_ports field itself
  defp check_strict_readiness(nil, name, replica_ports, true) when replica_ports != [] do
    label = if blank?(name), do: "an application with no name set", else: name

    raise(
      "#{label}: readiness is required because strict_readiness is enabled and " <>
        "replica_ports is configured. Set a readiness section (http or an otp function), " <>
        "set readiness: {type: otp} to keep the boot-only check as an explicit choice, " <>
        "or set strict_readiness: false to go back to the warning-only default."
    )
  end

  defp check_strict_readiness(data, _name, _replica_ports, _strict_readiness), do: data

  # The Oban page of the dashboard is offered only for an application that has this section
  defp parse_oban(nil), do: nil

  defp parse_oban(%{} = data) do
    ssl = parse_oban_ssl(data["ssl"])

    %Foundation.Yaml.Oban{
      database_url_env: parse_oban_database_url_env(data["database_url_env"]),
      ssl: ssl,
      cacertfile: parse_oban_cacertfile(data["cacertfile"], ssl),
      pool_size: parse_oban_pool_size(data["pool_size"]),
      prefix: parse_oban_prefix(data["prefix"])
    }
  end

  defp parse_oban(value),
    do: raise("oban #{inspect(value)} not supported, expected a map, {} for the defaults")

  defp parse_oban_database_url_env(nil), do: %Foundation.Yaml.Oban{}.database_url_env
  defp parse_oban_database_url_env(key) when is_binary(key) and key != "", do: key

  defp parse_oban_database_url_env(key),
    do:
      raise(
        "oban database_url_env #{inspect(key)} not supported, expected the name of an " <>
          "environment variable"
      )

  defp parse_oban_ssl(nil), do: %Foundation.Yaml.Oban{}.ssl
  defp parse_oban_ssl(value) when is_boolean(value), do: value

  defp parse_oban_ssl(value),
    do: raise("oban ssl #{inspect(value)} not supported, expected a boolean")

  defp parse_oban_cacertfile(nil, _ssl), do: nil
  defp parse_oban_cacertfile(path, true) when is_binary(path) and path != "", do: path

  defp parse_oban_cacertfile(path, true),
    do: raise("oban cacertfile #{inspect(path)} not supported, expected the path of a file")

  defp parse_oban_cacertfile(_path, false),
    do: raise("oban cacertfile is set and ssl is not, set ssl: true to use it")

  defp parse_oban_pool_size(nil), do: %Foundation.Yaml.Oban{}.pool_size
  defp parse_oban_pool_size(size) when is_integer(size) and size > 0, do: size

  defp parse_oban_pool_size(size),
    do: raise("oban pool_size #{inspect(size)} not supported, expected an integer above 0")

  # The prefix goes into SQL as an identifier, so only what is one is taken
  defp parse_oban_prefix(nil), do: %Foundation.Yaml.Oban{}.prefix

  defp parse_oban_prefix(prefix) when is_binary(prefix) do
    if Regex.match?(~r/\A[a-z_][a-z0-9_]*\z/, prefix) do
      prefix
    else
      raise "oban prefix #{inspect(prefix)} not supported, expected a schema name in lower case"
    end
  end

  defp parse_oban_prefix(prefix),
    do:
      raise("oban prefix #{inspect(prefix)} not supported, expected a schema name in lower case")

  defp parse_application_secrets(nil), do: nil

  defp parse_application_secrets(%{} = data) do
    adapter = data["adapter"]

    %Foundation.Yaml.Secrets{
      adapter: application_secrets_adapter(adapter),
      path: application_secrets_path(adapter, data["path"])
    }
  end

  defp parse_application_secrets(value),
    do: raise("application secrets #{inspect(value)} not supported, expected adapter and path")

  # The adapters that read the secrets of one application: a 1Password item, whose fields
  # become its environment, or a directory of files, one secret per file
  defp application_secrets_adapter("1password-connect"),
    do: Foundation.ConfigProvider.Secrets.OnePasswordConnect

  defp application_secrets_adapter("1password-cli"),
    do: Foundation.ConfigProvider.Secrets.OnePasswordCli

  defp application_secrets_adapter("directory"),
    do: Foundation.ConfigProvider.Secrets.Directory

  defp application_secrets_adapter(adapter),
    do:
      raise(
        "application secrets adapter #{inspect(adapter)} not supported, " <>
          "expected 1password-connect, 1password-cli or directory"
      )

  # Checked when the YAML loads, so a path that can never be read is not found at the first start
  defp application_secrets_path("directory", path) when is_binary(path) and path != "", do: path

  defp application_secrets_path("directory", path),
    do: raise("application secrets path #{inspect(path)} not supported, expected a directory")

  defp application_secrets_path(_adapter, path) do
    case Foundation.OnePassword.parse_path(path) do
      {:ok, _vault, _item} -> path
      {:error, _reason} -> raise(Foundation.OnePassword.path_error(path))
    end
  end

  # An http probe against a port_key missing from replica_ports never passes. For readiness the
  # only trace is a generic "not ready yet" debug line, and for liveness a running application
  # reported as hung, so this is checked once at load
  defp check_probe_port(%{type: :http, port_key: port_key} = probe, section, data) do
    if Enum.any?(parse_ports(data["replica_ports"]), &(&1.key == port_key)) do
      probe
    else
      raise("#{section} port_key #{inspect(port_key)} is not a key in replica_ports")
    end
  end

  defp check_probe_port(probe, _section, _data), do: probe

  # The Module.function/0 string parses as an Elixir module path, which an Erlang or Gleam
  # node has no code for, so this is checked once at load instead of ghosting the version
  # after deploy_rollback_timeout_ms on every readiness probe
  defp check_readiness_function(%Readiness{function: {_, _, _}} = readiness, language) do
    if Foundation.Language.adapter_for(language).readiness_function_supported?() do
      readiness
    else
      raise "readiness function not supported for language #{inspect(language)}, expected elixir"
    end
  end

  defp check_readiness_function(readiness, _language), do: readiness

  # Whether an instance writes a crash dump, and how many of them stay
  defp parse_crash_dump(nil), do: %Foundation.Yaml.CrashDump{}

  defp parse_crash_dump(%{} = data) do
    %Foundation.Yaml.CrashDump{
      enabled: parse_crash_dump_enabled(data["enabled"]),
      keep: parse_crash_dump_keep(data["keep"])
    }
  end

  defp parse_crash_dump(value),
    do:
      raise("crash_dump #{inspect(value)} not supported, expected a section with enabled or keep")

  defp parse_crash_dump_enabled(nil), do: %Foundation.Yaml.CrashDump{}.enabled
  defp parse_crash_dump_enabled(enabled) when is_boolean(enabled), do: enabled

  defp parse_crash_dump_enabled(value),
    do: raise("crash_dump enabled #{inspect(value)} not supported, expected true or false")

  defp parse_crash_dump_keep(nil), do: %Foundation.Yaml.CrashDump{}.keep
  defp parse_crash_dump_keep(keep) when is_integer(keep) and keep >= 1, do: keep

  defp parse_crash_dump_keep(value),
    do: raise("crash_dump keep #{inspect(value)} not supported, expected a number, 1 or more")

  defp parse_readiness(nil), do: %Readiness{}

  defp parse_readiness(%{} = data) do
    type = parse_readiness_type(data["type"])

    %Readiness{
      type: type,
      min_ready_ms: parse_min_ready_ms(data["min_ready_ms"]),
      function: parse_readiness_function(type, data["function"]),
      scheme: parse_probe_scheme("readiness", data["scheme"]),
      port_key: parse_probe_port_key("readiness", type, data["port_key"]),
      path: parse_probe_path("readiness", type, data["path"])
    }
  end

  defp parse_readiness(value),
    do: raise("readiness #{inspect(value)} not supported, expected a section with type")

  defp parse_readiness_type(type) when type in [nil, "otp"], do: :otp
  defp parse_readiness_type("timeout"), do: :timeout
  defp parse_readiness_type("http"), do: :http

  defp parse_readiness_type(type),
    do: raise("readiness type #{inspect(type)} not supported, expected timeout, otp or http")

  # The http fields are the same for the readiness and the liveness sections, the section is
  # only named in the error
  defp parse_probe_scheme(_section, nil), do: %Readiness{}.scheme
  defp parse_probe_scheme(_section, scheme) when scheme in ["http", "https"], do: scheme

  defp parse_probe_scheme(section, scheme),
    do: raise("#{section} scheme #{inspect(scheme)} not supported, expected http or https")

  defp parse_probe_port_key(_section, :http, port_key)
       when is_binary(port_key) and port_key != "",
       do: port_key

  defp parse_probe_port_key(section, :http, port_key),
    do: raise("#{section} http requires port_key, got #{inspect(port_key)}")

  defp parse_probe_port_key(_section, _type, port_key), do: port_key

  defp parse_probe_path(_section, :http, "/" <> _rest = path), do: path

  defp parse_probe_path(section, :http, path),
    do: raise("#{section} http requires path starting with /, got #{inspect(path)}")

  defp parse_probe_path(_section, _type, path), do: path

  defp parse_readiness_function(_type, nil), do: nil

  defp parse_readiness_function(:otp, function) when is_binary(function) do
    case Regex.run(
           ~r/^((?:[A-Z][A-Za-z0-9_]*\.)*[A-Z][A-Za-z0-9_]*)\.([a-z_][A-Za-z0-9_]*[?!]?)\/(\d+)$/,
           function
         ) do
      [_, module, name, "0"] ->
        {Module.concat(String.split(module, ".")), String.to_atom(name), 0}

      [_, _module, _name, arity] ->
        raise(
          "readiness function #{inspect(function)} not supported, expected arity 0, got #{arity}"
        )

      nil ->
        raise(
          "readiness function #{inspect(function)} not supported, expected a string in Module.function/0 format"
        )
    end
  end

  defp parse_readiness_function(:otp, function),
    do:
      raise(
        "readiness function #{inspect(function)} not supported, expected a string in Module.function/0 format"
      )

  defp parse_readiness_function(type, function),
    do:
      raise(
        "readiness function #{inspect(function)} not supported for type #{inspect(type)}, expected otp"
      )

  defp parse_min_ready_ms(nil), do: %Readiness{}.min_ready_ms
  defp parse_min_ready_ms(value) when is_integer(value) and value >= 0, do: value

  defp parse_min_ready_ms(value) do
    raise(
      "readiness min_ready_ms #{inspect(value)} not supported, expected a non negative integer"
    )
  end

  defp parse_liveness(nil), do: nil

  defp parse_liveness(%{} = data) do
    type = parse_liveness_type(data["type"])

    %Liveness{
      type: type,
      period_ms: parse_liveness_period_ms(data["period_ms"]),
      failure_threshold: parse_failure_threshold(data["failure_threshold"]),
      enable_restart: parse_liveness_enable_restart(data["enable_restart"]),
      scheme: parse_probe_scheme("liveness", data["scheme"]),
      port_key: parse_probe_port_key("liveness", type, data["port_key"]),
      path: parse_probe_path("liveness", type, data["path"])
    }
  end

  defp parse_liveness(value),
    do: raise("liveness #{inspect(value)} not supported, expected a section with type")

  defp parse_liveness_type(type) when type in [nil, "otp"], do: :otp
  defp parse_liveness_type("http"), do: :http

  defp parse_liveness_type(type),
    do: raise("liveness type #{inspect(type)} not supported, expected otp or http")

  # The probes are scheduled on a tick of one second, so a shorter period cannot be honored
  defp parse_liveness_period_ms(nil), do: %Liveness{}.period_ms
  defp parse_liveness_period_ms(value) when is_integer(value) and value >= 1_000, do: value

  defp parse_liveness_period_ms(value),
    do:
      raise(
        "liveness period_ms #{inspect(value)} not supported, expected an integer of at least 1000"
      )

  defp parse_failure_threshold(nil), do: %Liveness{}.failure_threshold
  defp parse_failure_threshold(value) when is_integer(value) and value > 0, do: value

  defp parse_failure_threshold(value),
    do:
      raise(
        "liveness failure_threshold #{inspect(value)} not supported, expected a positive integer"
      )

  # NOTE: enable_restart is a boolean, || would promote an explicit false to the default. Unlike
  #       monitoring, liveness defaults to false: the BEAM already restarts a crashed process on
  #       its own, and restarting every replica during a shared dependency outage makes it worse
  defp parse_liveness_enable_restart(nil), do: false

  defp parse_liveness_enable_restart(enable_restart) when is_boolean(enable_restart),
    do: enable_restart

  defp parse_liveness_enable_restart(value),
    do: raise("liveness enable_restart #{inspect(value)} not supported, expected true or false")

  defp parse_ports(nil), do: []

  defp parse_ports(ports) do
    Enum.map(ports, fn port ->
      %Ports{
        key: port["key"],
        base: port["base"]
      }
    end)
  end

  defp parse_env(nil), do: []

  defp parse_env(env_list) do
    Enum.map(env_list, fn %{"key" => key, "value" => value} ->
      "#{key}=#{value}"
    end)
  end

  defp parse_certificates(nil), do: []

  defp parse_certificates(certs) do
    Enum.map(certs, &parse_certificate/1)
  end

  defp parse_certificate(data) do
    %Foundation.Yaml.Certificate{
      type: data["type"] |> String.to_atom(),
      domains: data["domains"] || [],
      certificate_check_interval_ms:
        data["certificate_check_interval_ms"] || @default_certificate_check_interval_ms,
      dns_propagation_timeout_ms:
        data["dns_propagation_timeout_ms"] || @default_certificate_dns_propagation_timeout_ms,
      dns_check_interval_ms:
        data["dns_check_interval_ms"] || @default_certificate_dns_check_interval_ms,
      renew_before_days: data["renew_before_days"] || @default_certificate_renew_before_days,
      dns_provider: parse_dns_provider(data["dns_provider"]),
      dns_options: parse_dns_options(data["dns_options"]),
      acme_provider: parse_acme_provider(data["acme_provider"]),
      acme_options: parse_acme_options(data["acme_options"]),
      importer: parse_importer(data["importer"]),
      importer_options: parse_importer_options(data["importer_options"]),
      storage_options: parse_storage_options(data["storage_options"])
    }
  end

  defp parse_dns_provider("route53"), do: Foundation.Certificates.DNSProvider.Route53
  defp parse_dns_provider("cloudflare"), do: Foundation.Certificates.DNSProvider.Cloudflare
  defp parse_dns_provider(provider), do: raise("DNS provider #{provider} not supported")

  defp parse_dns_options(nil), do: nil

  defp parse_dns_options(opts) do
    %Foundation.Yaml.Certificate.DnsOptions{
      ttl: opts["ttl"] || @default_certificate_dns_ttl,
      zone: opts["zone"],
      api_token: opts["api_token"]
    }
  end

  defp parse_acme_provider("lets_encrypt"), do: Foundation.Certificates.ACMEProvider.LetsEncrypt
  defp parse_acme_provider(provider), do: raise("ACME provider #{provider} not supported")

  defp parse_acme_options(nil), do: nil

  defp parse_acme_options(opts) do
    %Foundation.Yaml.Certificate.AcmeOptions{
      contact_email: opts["contact_email"],
      url: opts["url"] || @default_certificate_acme_client_url,
      key_size: opts["key_size"] || @default_certificate_acme_key_size,
      propagation_timeout_ms:
        opts["propagation_timeout_ms"] || @default_certificate_acme_propagation_timeout_ms,
      check_interval_ms: opts["check_interval_ms"] || @default_certificate_acme_check_interval_ms
    }
  end

  defp parse_importer("route53"), do: Foundation.Certificates.Importer.Route53
  defp parse_importer(importer), do: raise("Importer #{importer} not supported")

  defp parse_storage_options(nil), do: nil

  defp parse_storage_options(opts) do
    %Certificate.StorageOptions{
      certificate_path: opts["certificate_path"],
      private_key_path: opts["private_key_path"]
    }
  end

  defp parse_importer_options(nil), do: nil

  defp parse_importer_options(opts) do
    %Foundation.Yaml.Certificate.ImporterOptions{
      certificate_arn: opts["certificate_arn"]
    }
  end

  defp parse_notifications(nil), do: []

  defp parse_notifications(notifications) do
    Enum.map(notifications, &parse_notification/1)
  end

  defp parse_notification(data) do
    %Foundation.Yaml.Notification{
      adapter: notification_adapter(data["adapter"]),
      url: data["url"],
      enabled: data["enabled"] != false,
      events: parse_notification_events(data["events"] || []),
      options: parse_notification_options(data["options"])
    }
  end

  defp parse_notification_options(nil), do: %Foundation.Yaml.Notification.Options{}

  defp parse_notification_options(opts) do
    %Foundation.Yaml.Notification.Options{
      routing_key: opts["routing_key"],
      username: opts["username"],
      icon_emoji: opts["icon_emoji"]
    }
  end

  defp notification_adapter("webhook"), do: Foundation.Notifications.Webhook
  defp notification_adapter("slack"), do: Foundation.Notifications.Slack
  defp notification_adapter("pagerduty"), do: Foundation.Notifications.PagerDuty
  defp notification_adapter(adapter), do: raise("Notification adapter #{adapter} not supported")

  @valid_notification_events ~w(
    crash_restart
    deployment_started
    deployment_complete
    application_ready
    watchdog_threshold_exceeded
    watchdog_threshold_warning
    certificate_renewed
    certificate_valid
    certificate_failed
    deployment_shutdown
    config_changed
    config_change_applied
    pre_command_failed
    release_verification_failed
    version_ghosted
    pipeline_not_started
    deployment_rollback
    liveness_probe_failed
  )

  defp parse_notification_events(events) do
    if "all" in events do
      @valid_notification_events
    else
      Enum.map(events, &parse_notification_event/1)
    end
  end

  defp parse_notification_event(event) when event in @valid_notification_events, do: event
  defp parse_notification_event(event), do: raise("Unknown notification event: #{event}")

  defp parse_self_upgrade(nil), do: %Foundation.Yaml.SelfUpgrade{}

  defp parse_self_upgrade(data) do
    %Foundation.Yaml.SelfUpgrade{
      enabled: data["enabled"] || @default_self_upgrade_enabled,
      interval_ms: data["interval_ms"] || @default_self_upgrade_interval_ms,
      source: data["source"] || @default_self_upgrade_source,
      dist_base_url: data["dist_base_url"],
      installer_script: data["installer_script"] || @default_self_upgrade_installer_script
    }
  end
end
