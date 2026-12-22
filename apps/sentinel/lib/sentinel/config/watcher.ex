defmodule Sentinel.Config.Watcher do
  @moduledoc """
  Monitors the Deployex YAML configuration file for changes to upgradable fields.

  Periodically checks the configuration file for changes by comparing checksums.
  When changes are detected in upgradable fields, generates a detailed diff of 
  modifications and holds them in a pending state until explicitly applied.

  ## Upgradable Fields

  Only a subset of configuration fields can be upgraded at runtime without restart:
  - logs_retention_time_ms
  - metrics_retention_time_ms
  - releases_retention
  - monitoring settings
  - notifications
  - auth (OAuth sign-in), except the client_secret
  - application configurations

  Fields like account_name, hostname, and cloud credentials are intentionally
  excluded as they require system-level restart.
  """

  use GenServer
  require Logger

  alias Deployer.Engine
  alias Deployer.Engine.Supervisor, as: EngineSupervisor
  alias Deployer.Monitor
  alias Deployer.Monitor.Supervisor, as: MonitorSupervisor
  alias Foundation.Catalog
  alias Foundation.Catalog.Local
  alias Foundation.Certificate
  alias Foundation.Notifications
  alias Foundation.Yaml
  alias Sentinel.Config.Changes
  alias Sentinel.Config.Upgradable
  alias Sentinel.Logs

  # 30 seconds
  @default_check_interval_ms 30_000

  @pubsub_topic_new "deployex::config::changes::new"
  @pubsub_topic_apply "deployex::config::changes::apply"
  @pubsub_topic_auth_apply "deployex::config::auth::apply"

  # Keys of the :deployex_web OAuth env that come from the YAML auth section
  @auth_env_keys [:provider, :client_id, :redirect_uri, :team_domain, :audience, :allowlist]

  defmodule State do
    @moduledoc false
    defstruct [
      :current_config,
      :pending_config,
      :pending_changes,
      :check_interval_ms
    ]

    @type t :: %__MODULE__{
            current_config: Upgradable.t(),
            pending_config: Upgradable.t() | nil,
            pending_changes: Changes.t() | nil,
            check_interval_ms: non_neg_integer()
          }
  end

  ### ==========================================================================
  ### GenServer Callbacks
  ### ==========================================================================

  @doc """
  Starts the configuration watcher GenServer.
  """
  def start_link(args \\ []) do
    name = Keyword.get(args, :name, __MODULE__)

    GenServer.start_link(__MODULE__, args, name: name)
  end

  @impl true
  def init(args) do
    check_interval_ms = Keyword.get(args, :check_interval_ms, @default_check_interval_ms)

    # Load initial configuration from application environment
    current_config = Upgradable.from_app_env()

    Logger.info("Initializing ConfigWatcher for YAML configuration")

    state = %State{
      current_config: current_config,
      pending_config: nil,
      pending_changes: nil,
      check_interval_ms: check_interval_ms
    }

    schedule_check(state.check_interval_ms)

    {:ok, state}
  end

  @impl true
  def handle_call(:get_pending_changes, _from, %State{pending_config: nil} = state) do
    {:reply, {:error, :no_pending_changes}, state}
  end

  def handle_call(:get_pending_changes, _from, %State{pending_config: _config} = state) do
    {:reply, {:ok, state.pending_changes}, state}
  end

  def handle_call(:apply_changes, _from, %State{pending_config: nil} = state) do
    {:reply, {:error, :no_pending_changes}, state}
  end

  def handle_call(:apply_changes, _from, %State{} = state) do
    {:reply, :ok, apply_pending(state)}
  end

  @impl true
  def handle_info(:check_config, state) do
    new_state = check_for_changes(state)
    schedule_check(state.check_interval_ms)
    {:noreply, new_state}
  end

  ### ==========================================================================
  ### Public API
  ### ==========================================================================

  @doc """
  Gets pending configuration changes if any exist.

  Returns a map with detailed information about what changed between
  the current and pending configurations.
  """
  @spec get_pending_changes(server :: GenServer.server()) ::
          {:ok, Changes.t()} | {:error, :no_pending_changes}
  def get_pending_changes(server \\ __MODULE__) do
    GenServer.call(server, :get_pending_changes)
  end

  @doc """
  Applies the pending configuration changes.
  """
  @spec apply_changes(server :: GenServer.server()) :: :ok | {:error, :no_pending_changes}
  def apply_changes(server \\ __MODULE__) do
    GenServer.call(server, :apply_changes)
  end

  @doc """
  Subscribe to receive notification when new changes are available
  """
  @spec subscribe_new_config() :: :ok
  def subscribe_new_config do
    Phoenix.PubSub.subscribe(Foundation.PubSub, @pubsub_topic_new)
  end

  @doc """
  Subscribe to receive notification to apply new changes
  """
  @spec subscribe_apply_new_config() :: :ok
  def subscribe_apply_new_config do
    Phoenix.PubSub.subscribe(Foundation.PubSub, @pubsub_topic_apply)
  end

  @doc """
  Subscribe to receive notification when a change to the auth config was applied, so
  open sessions can check their access again
  """
  @spec subscribe_auth_apply() :: :ok
  def subscribe_auth_apply do
    Phoenix.PubSub.subscribe(Foundation.PubSub, @pubsub_topic_auth_apply)
  end

  ### ==========================================================================
  ### Private Functions
  ### ==========================================================================

  defp schedule_check(interval_ms) do
    Process.send_after(self(), :check_config, interval_ms)
  end

  defp check_for_changes(state) do
    case load_yaml(state) do
      {:ok, %Yaml{} = yaml_config} ->
        handle_yaml_change(state, yaml_config)

      {:error, :unchanged} ->
        # NOTE: The YAML file may have returned to the original values, matching the checksum,
        #       pending changes need to be cleaned
        notify_if_removed(state)

        %{state | pending_config: nil, pending_changes: nil}

      {:error, :not_found} ->
        state

      {:error, reason} ->
        Logger.error("ConfigWatcher: Failed to load YAML configuration: #{inspect(reason)}")
        state
    end
  end

  # A value the YAML does not take raises when it is parsed. That stops DeployEx when it
  # starts, and here it is an error like any other: the file is read again at the next check
  defp load_yaml(state) do
    Yaml.load(%Yaml{config_checksum: state.current_config.config_checksum})
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp handle_yaml_change(state, yaml_config) do
    # Extract upgradable fields from YAML
    yaml_upgradable = Upgradable.from_yaml(yaml_config)

    # Check for changes in upgradable fields
    case compute_changes(state.current_config, yaml_upgradable) do
      %{changes_count: 0} ->
        Logger.info("ConfigWatcher: No changes in upgradable fields")

        notify_if_removed(state)

        %{state | current_config: yaml_upgradable, pending_config: nil, pending_changes: nil}

      pending_changes ->
        # Notify Changes were added
        if is_nil(state.pending_config) or
             state.pending_config.config_checksum != yaml_upgradable.config_checksum do
          Logger.warning(
            "ConfigWatcher: Detected #{pending_changes.changes_count} change(s) in upgradable fields: #{inspect(Map.keys(pending_changes.summary))}"
          )

          Phoenix.PubSub.broadcast(
            Foundation.PubSub,
            @pubsub_topic_new,
            {:watcher_config_new, Node.self(), pending_changes}
          )

          Notifications.notify("config_changed", %{
            node: Node.self(),
            changes_count: pending_changes.changes_count,
            fields: pending_changes.summary |> Map.keys() |> Enum.map(&to_string/1)
          })
        end

        state = %{state | pending_config: yaml_upgradable, pending_changes: pending_changes}

        # With config_auto_apply in the file that was just read, nobody is waited for
        if yaml_config.config_auto_apply do
          Logger.info("ConfigWatcher: config_auto_apply is on, applying the change(s)")
          apply_pending(state)
        else
          state
        end
    end
  end

  # Applies the pending changes, which become the current configuration
  defp apply_pending(%State{} = state) do
    Logger.info("ConfigWatcher: Applying pending configuration changes")

    summary = state.pending_changes.summary

    apply_pre_config_changes(summary)

    # Build configuration updates from pending changes
    config_updates = build_config_updates(state.pending_changes.summary)

    # Apply all configuration updates at once
    Application.put_all_env(config_updates)

    # node_info/1 looks applications up in a cache Local keeps beside :foundation's
    # :applications env; refresh it now that the new list is applied, the same way
    # setup_all_apps/0 does at boot, so apply_post_config_changes/1 below (and anything
    # that resolves an added application's instances afterwards) sees it
    if Map.has_key?(summary, :applications), do: Local.refresh_applications_cache()

    apply_post_config_changes(summary)

    Logger.info("ConfigWatcher: Successfully applied configuration updates")

    Notifications.notify("config_change_applied", %{
      node: Node.self(),
      changes_count: state.pending_changes.changes_count,
      fields: state.pending_changes.summary |> Map.keys() |> Enum.map(&to_string/1)
    })

    # Notify subscribers about new changes
    Phoenix.PubSub.broadcast(
      Foundation.PubSub,
      @pubsub_topic_apply,
      {:watcher_config_apply, Node.self(), state.pending_changes}
    )

    # Clear any review/apply prompt still shown for the pending changes just applied
    Phoenix.PubSub.broadcast(
      Foundation.PubSub,
      @pubsub_topic_new,
      {:watcher_config_new, Node.self(), nil}
    )

    %State{
      state
      | current_config: state.pending_config,
        pending_config: nil,
        pending_changes: nil
    }
  end

  defp notify_if_removed(%{pending_config: nil}), do: :ok

  defp notify_if_removed(%{pending_config: _pending_config}) do
    Logger.info("ConfigWatcher: Normalized change(s)")

    Phoenix.PubSub.broadcast(
      Foundation.PubSub,
      @pubsub_topic_new,
      {:watcher_config_new, Node.self(), nil}
    )
  end

  defp compute_changes(old_config, new_config) do
    summary = build_summary(old_config, new_config)

    %Changes{
      summary: summary,
      timestamp: DateTime.utc_now(),
      changes_count: summary |> Map.keys() |> length()
    }
  end

  defp build_summary(old, new) do
    %{}
    |> add_number_changes(:logs_retention_time_ms, old, new, :immediate)
    |> add_number_changes(:metrics_retention_time_ms, old, new, :immediate)
    |> add_number_changes(:releases_retention, old, new, :immediate)
    |> add_monitoring_changes(old, new, :immediate)
    |> add_notification_changes(old, new, :immediate)
    |> add_auth_changes(old, new, :immediate)
    |> add_application_changes(old, new)
  end

  defp add_number_changes(acc, field, old, new, strategy) do
    old_val = Map.get(old, field)
    new_val = Map.get(new, field)

    if new_val != nil and is_number(new_val) and old_val != new_val do
      Map.put(acc, field, %{old: old_val, new: new_val, apply_strategy: strategy})
    else
      acc
    end
  end

  defp add_string_changes(acc, field, old, new, strategy) do
    old_val = Map.get(old, field)
    new_val = Map.get(new, field)

    if new_val != nil and is_binary(new_val) and old_val != new_val do
      Map.put(acc, field, %{old: old_val, new: new_val, apply_strategy: strategy})
    else
      acc
    end
  end

  defp add_monitoring_changes(acc, old, new, strategy) do
    if diff_monitoring_list(old.monitoring, new.monitoring) != %{} do
      Map.put(acc, :monitoring, %{
        old: old.monitoring,
        new: new.monitoring,
        apply_strategy: strategy
      })
    else
      acc
    end
  end

  defp diff_monitoring_list(old_list, new_list) do
    old_map = Map.new(old_list)
    new_map = Map.new(new_list)

    all_types = (Map.keys(old_map) ++ Map.keys(new_map)) |> Enum.uniq()

    Enum.reduce(all_types, %{}, fn type, acc ->
      old_mon = Map.get(old_map, type)
      new_mon = Map.get(new_map, type)

      cond do
        old_mon == nil ->
          Map.put(acc, type, %{status: :added, config: new_mon})

        new_mon == nil ->
          Map.put(acc, type, %{status: :removed, config: old_mon})

        monitoring_differs?(old_mon, new_mon) ->
          Map.put(acc, type, %{status: :modified, old: old_mon, new: new_mon})

        true ->
          acc
      end
    end)
  end

  defp add_notification_changes(acc, old, new, strategy) do
    if normalize(old.notifications) != normalize(new.notifications) do
      Map.put(acc, :notifications, %{
        old: old.notifications,
        new: new.notifications,
        apply_strategy: strategy
      })
    else
      acc
    end
  end

  # A state kept across a hot upgrade from a version without auth has no :auth key
  defp add_auth_changes(acc, old, new, strategy) do
    old_auth = Map.get(old, :auth)

    if normalize(old_auth) != normalize(new.auth) do
      Map.put(acc, :auth, %{old: old_auth, new: new.auth, apply_strategy: strategy})
    else
      acc
    end
  end

  defp add_env_changes(acc, old_app, new_app, strategy) do
    old_env = Enum.sort(old_app.env)
    new_env = Enum.sort(new_app.env)

    if old_env == new_env do
      acc
    else
      Map.put(acc, :env, %{old: old_env, new: new_env, apply_strategy: strategy})
    end
  end

  # An application loaded by a version without readiness reads as the default
  defp add_readiness_changes(acc, old_app, new_app, strategy) do
    old_readiness = Map.get(old_app, :readiness) || %Foundation.Yaml.Readiness{}

    if old_readiness == new_app.readiness do
      acc
    else
      Map.put(acc, :readiness, %{
        old: old_readiness,
        new: new_app.readiness,
        apply_strategy: strategy
      })
    end
  end

  # An application loaded by a version without crash_dump reads as the default. An instance
  # that already runs keeps the variables it was started with until its next start
  defp add_crash_dump_changes(acc, old_app, new_app, strategy) do
    old_crash_dump = Map.get(old_app, :crash_dump) || %Foundation.Yaml.CrashDump{}
    new_crash_dump = Map.get(new_app, :crash_dump) || %Foundation.Yaml.CrashDump{}

    if old_crash_dump == new_crash_dump do
      acc
    else
      Map.put(acc, :crash_dump, %{
        old: old_crash_dump,
        new: new_crash_dump,
        apply_strategy: strategy
      })
    end
  end

  # An application loaded by a version without secrets reads as having none. An instance
  # that already runs keeps the secrets it was started with until its next deployment
  defp add_secrets_changes(acc, old_app, new_app, strategy) do
    old_secrets = Map.get(old_app, :secrets)
    new_secrets = Map.get(new_app, :secrets)

    if old_secrets == new_secrets do
      acc
    else
      Map.put(acc, :secrets, %{old: old_secrets, new: new_secrets, apply_strategy: strategy})
    end
  end

  defp add_replica_ports_changes(acc, old_app, new_app, strategy) do
    old_replica_ports = Enum.map(old_app.replica_ports, &"#{&1.key}=#{&1.base}") |> Enum.sort()
    new_replica_ports = Enum.map(new_app.replica_ports, &"#{&1.key}=#{&1.base}") |> Enum.sort()

    if old_replica_ports == new_replica_ports do
      acc
    else
      Map.put(acc, :replica_ports, %{
        old: old_app.replica_ports,
        new: new_app.replica_ports,
        apply_strategy: strategy
      })
    end
  end

  defp add_application_changes(acc, old, new) do
    diff = diff_applications(old.applications, new.applications)

    if diff != %{} do
      Map.put(acc, :applications, %{old: old.applications, new: new.applications, details: diff})
    else
      acc
    end
  end

  defp diff_applications(old_apps, new_apps) do
    old_map = Map.new(old_apps, fn app -> {app.name, app} end)
    new_map = Map.new(new_apps, fn app -> {app.name, app} end)

    all_names = (Map.keys(old_map) ++ Map.keys(new_map)) |> Enum.uniq()

    Enum.reduce(all_names, %{}, fn name, acc ->
      old_app = Map.get(old_map, name)
      new_app = Map.get(new_map, name)

      cond do
        old_app == nil ->
          Map.put(acc, name, %{status: :added, config: new_app, apply_strategies: [:immediate]})

        new_app == nil ->
          Map.put(acc, name, %{status: :removed, config: old_app, apply_strategies: [:immediate]})

        true ->
          changes = diff_application(old_app, new_app)

          # credo:disable-for-lines:3
          if changes != %{} do
            strategies =
              Enum.map(changes, fn {_field, %{apply_strategy: strategy}} -> strategy end)

            Map.put(acc, name, %{
              status: :modified,
              changes: changes,
              apply_strategies: strategies
            })
          else
            acc
          end
      end
    end)
  end

  defp diff_application(old_app, new_app) do
    %{}
    |> add_string_changes(:language, old_app, new_app, :next_deploy)
    |> add_number_changes(:replicas, old_app, new_app, :immediate)
    |> add_number_changes(:deploy_rollback_timeout_ms, old_app, new_app, :immediate)
    |> add_number_changes(:deploy_schedule_interval_ms, old_app, new_app, :immediate)
    |> add_number_changes(:shutdown_timeout_ms, old_app, new_app, :immediate)
    |> add_replica_ports_changes(old_app, new_app, :full_deploy)
    |> add_env_changes(old_app, new_app, :next_deploy)
    |> add_readiness_changes(old_app, new_app, :next_deploy)
    |> add_crash_dump_changes(old_app, new_app, :next_deploy)
    |> add_secrets_changes(old_app, new_app, :next_deploy)
    |> add_monitoring_changes(old_app, new_app, :immediate)
    |> add_certificates_changes(old_app, new_app, :immediate)
  end

  defp apply_pre_config_changes(summary) do
    Enum.each(summary, fn {key, change} ->
      case key do
        :applications ->
          # credo:disable-for-lines:1
          Enum.each(change.details, fn
            {name, %{status: :added}} ->
              Local.setup_new_app(name)

            {name, %{status: :removed}} ->
              Logger.warning("ConfigWatcher: Removing application: #{name}")
              EngineSupervisor.stop_deployment(name)
              MonitorSupervisor.stop(name)
              Certificate.stop_certificate_manager(name)
              Logs.stop_tailing_for_app(name)

            {name, %{status: :modified, changes: changes}} ->
              # credo:disable-for-lines:3
              Enum.each(changes, fn
                {:certificates, %{details: %{domains: %{status: status}}}}
                when status in [:removed, :modified] ->
                  # credo:disable-for-lines:2
                  Logger.warning("ConfigWatcher: Removing certificate manager for #{name}")
                  Certificate.stop_certificate_manager(name)

                  :ok

                _others ->
                  :ok
              end)
          end)

          :ok

        :notifications ->
          Logger.warning("ConfigWatcher: Stopping all notification workers for update")
          Notifications.stop_notification_manager()
          :ok

        _ ->
          :ok
      end
    end)
  end

  defp apply_post_config_changes(summary) do
    Enum.each(summary, fn {key, change} ->
      case key do
        :applications ->
          Enum.each(change.details, fn
            {name, %{status: :added}} ->
              application = Enum.find(change.new, &(&1.name == name))
              Monitor.init_monitor_supervisor(name)
              Engine.init_worker(application)
              Certificate.start_certificate_manager(name, application.certificates)
              :ok

            {name, %{status: :modified, changes: changes}} ->
              # NOTE: Move all changes that require a full redeployment to the end of the applied list.
              changes
              |> Enum.reduce([], fn
                {_field, %{apply_strategy: :full_deploy}} = value, acc ->
                  acc ++ [value]

                value, acc ->
                  [value] ++ acc
              end)
              # credo:disable-for-lines:5
              |> Enum.each(fn
                {:monitoring, _diff} ->
                  Sentinel.Watchdog.reset_app_statistics(name)
                  :ok

                {:certificates, %{details: %{domains: %{status: status, config: config}}}}
                when status in [:added, :modified] ->
                  Certificate.start_certificate_manager(name, [config])

                  :ok

                # Both are read from Catalog.applications() at the point they are used -
                # shutdown_timeout_ms when the application is stopped, crash_dump when its
                # OS process is started - not from Deployer.Engine.Worker's state, which
                # has no field for either, so there is nothing to push into it here
                {field, _change} when field in [:shutdown_timeout_ms, :crash_dump] ->
                  :ok

                # An instance stuck on a language with no adapter has no retry timer of its
                # own (see Deployer.Monitor.Application.run_service/2), so the only way it
                # starts without a new deploy is the YAML's language changing, here
                {:language, %{old: _old, new: new}} ->
                  Engine.Worker.updated_state_values(name, %{language: new})
                  retry_stuck_instances(name)
                  :ok

                {field, %{old: _old, new: new}} ->
                  # NOTE: the application restat occurs based on the field change
                  Engine.Worker.updated_state_values(name, Map.put(%{}, field, new))

                  :ok
              end)

              :ok

            _ ->
              :ok
          end)

          :ok

        :monitoring ->
          Sentinel.Watchdog.reset_app_statistics("deployex")
          :ok

        :notifications ->
          Notifications.start_notification_manager(change.new)
          :ok

        :metrics_retention_time_ms ->
          ObserverWeb.Telemetry.update_data_retention_period(change.new)
          :ok

        :logs_retention_time_ms ->
          Sentinel.Logs.update_data_retention_period(change.new)
          :ok

        # The sign-in reads the new values from the :deployex_web env on each request. Open
        # LiveView sessions are told to check their access again.
        :auth ->
          warn_if_oauth_secret_missing(change.new)

          Phoenix.PubSub.broadcast(
            Foundation.PubSub,
            @pubsub_topic_auth_apply,
            {:watcher_auth_apply, Node.self()}
          )

          :ok

        # The new value is written to :foundation app env by build_config_updates/1, and
        # prune_old_releases/1 reads it on the next hot upgrade, so there is nothing to do here
        :releases_retention ->
          :ok
      end
    end)
  end

  # A no-op on an instance that is already running, see Deployer.Monitor.retry_run_service/1
  defp retry_stuck_instances(name) do
    for sname <- Monitor.list(), match?(%{name: ^name}, Catalog.node_info(sname)) do
      Monitor.retry_run_service(sname)
    end

    :ok
  end

  defp build_config_updates(summary) do
    Enum.reduce(summary, [], fn {key, change}, acc ->
      case key do
        :metrics_retention_time_ms ->
          add_observer_web_config(acc, change.new)

        :auth ->
          add_auth_config(acc, change.new)

        _ ->
          add_foundation_config(acc, key, change.new)
      end
    end)
  end

  defp add_foundation_config(config_list, key, value) do
    foundation_config = Keyword.get(config_list, :foundation, [])
    updated_foundation = Keyword.put(foundation_config, key, value)
    Keyword.put(config_list, :foundation, updated_foundation)
  end

  defp add_observer_web_config(config_list, retention_time_ms) do
    Keyword.put(config_list, :observer_web, data_retention_period: retention_time_ms)
  end

  # Replaces only the keys that come from the YAML, so the client_secret set by the secrets
  # provider is kept. A removed auth section leaves OAuth off, since it has no client_id.
  defp add_auth_config(config_list, auth) do
    current = Application.get_env(:deployex_web, DeployexWeb.OAuth, [])

    updated =
      if auth do
        Keyword.merge(current, Map.take(auth, @auth_env_keys) |> Map.to_list())
      else
        Keyword.drop(current, @auth_env_keys)
      end

    Keyword.put(config_list, :deployex_web, [{DeployexWeb.OAuth, updated}])
  end

  # The client_secret is fetched only when DeployEx starts, so it cannot arrive with the YAML
  defp warn_if_oauth_secret_missing(nil), do: :ok

  defp warn_if_oauth_secret_missing(_auth) do
    client_secret = Application.get_env(:deployex_web, DeployexWeb.OAuth, [])[:client_secret]

    if client_secret in [nil, ""] do
      Logger.warning(
        "ConfigWatcher: OAuth sign-in stays off until DEPLOYEX_OAUTH_CLIENT_SECRET is set, which is read when DeployEx starts"
      )
    end

    :ok
  end

  defp monitoring_differs?(old_mon, new_mon) do
    old_map = Map.drop(old_mon, [:__struct__])
    new_map = Map.drop(new_mon, [:__struct__])

    (Map.keys(old_map) ++ Map.keys(new_map))
    |> Enum.uniq()
    |> Enum.any?(fn key ->
      Map.get(old_map, key) != Map.get(new_map, key)
    end)
  end

  defp add_certificates_changes(acc, old_app, new_app, strategy) do
    diff = diff_certificates(old_app.certificates, new_app.certificates)

    if diff != %{} do
      Map.put(acc, :certificates, %{
        old: old_app.certificates,
        new: new_app.certificates,
        details: diff,
        apply_strategy: strategy
      })
    else
      acc
    end
  end

  defp diff_certificates(old_list, new_list) do
    old_map = Map.new(old_list, &{&1.type, &1})
    new_map = Map.new(new_list, &{&1.type, &1})

    all_types = (Map.keys(old_map) ++ Map.keys(new_map)) |> Enum.uniq()

    Enum.reduce(all_types, %{}, fn type, acc ->
      old_cert = Map.get(old_map, type)
      new_cert = Map.get(new_map, type)

      cond do
        old_cert == nil ->
          Map.put(acc, type, %{status: :added, config: new_cert})

        new_cert == nil ->
          Map.put(acc, type, %{status: :removed, config: old_cert})

        normalize(old_cert) != normalize(new_cert) ->
          changes = diff_certificate_fields(old_cert, new_cert)
          Map.put(acc, type, %{status: :modified, config: new_cert, changes: changes})

        true ->
          acc
      end
    end)
  end

  defp diff_certificate_fields(old_cert, new_cert) do
    [
      :domains,
      :renew_before_days,
      :certificate_check_interval_ms,
      :dns_propagation_timeout_ms,
      :dns_check_interval_ms,
      :dns_provider,
      :dns_options,
      :acme_provider,
      :acme_options,
      :importer,
      :importer_options,
      :storage_options
    ]
    |> Enum.reduce(%{}, fn field, acc ->
      old_val = Map.get(old_cert, field)
      new_val = Map.get(new_cert, field)

      if normalize(old_val) != normalize(new_val) do
        Map.put(acc, field, %{old: old_val, new: new_val})
      else
        acc
      end
    end)
  end

  defp normalize(value) when is_struct(value) do
    value
    |> Map.from_struct()
    |> Enum.into(%{}, fn {k, v} -> {k, normalize(v)} end)
  end

  defp normalize(value) when is_map(value) do
    Enum.into(value, %{}, fn {k, v} -> {k, normalize(v)} end)
  end

  defp normalize(value) when is_list(value) do
    Enum.map(value, &normalize/1)
  end

  defp normalize(value), do: value
end
