defmodule Deployer.Status.Application do
  @moduledoc """
  Module that host the current state and also provide functions to handle it
  """

  use GenServer

  @behaviour Deployer.Status.Adapter

  alias Deployer.Github
  alias Deployer.Monitor
  alias Deployer.Status
  alias Deployer.Status.Db
  alias Deployer.Status.Endpoints
  alias Deployer.Status.Logo
  alias Deployer.Status.Versions
  alias Foundation.Catalog
  alias Foundation.Certificates.PublicKey
  alias Foundation.Common
  alias Foundation.Language

  @update_apps_interval :timer.seconds(1)
  @apps_data_updated_topic "deployex::monitoring_app_updated"
  @ghosted_versions_topic "deployex::ghosted_versions"

  @manual_version_max_list 10
  @mtls_certificate_refresh_seconds 3_600

  ### ==========================================================================
  ### Callback GenServer functions
  ### ==========================================================================
  def start_link(args) do
    name = Keyword.get(args, :name, __MODULE__)

    GenServer.start_link(__MODULE__, args, name: name)
  end

  @impl true
  def init(args) do
    Process.flag(:trap_exit, true)

    args
    |> Keyword.get(:update_apps_interval, @update_apps_interval)
    |> :timer.send_interval(:update_apps)

    {:ok, %{monitoring: []}}
  end

  @impl true
  def handle_call(:monitoring, _from, state) do
    {:reply, {:ok, state.monitoring}, state}
  end

  def handle_call({:set_mode, name, mode, version}, _from, state) do
    res = do_set_mode(name, mode, version)
    {:reply, res, state}
  end

  @impl true
  # credo:disable-for-lines:1
  def handle_info(:update_apps, state) do
    deployex = update_deployex_app()

    # Retrieve all nodes currently deployed
    deployed_monitored_apps =
      Monitor.list()
      |> Enum.reduce(%{}, fn sname, acc ->
        case Catalog.node_info(sname) do
          nil ->
            acc

          %{name: name} = info ->
            current = acc[name] || []
            Map.put(acc, name, current ++ [info])
        end
      end)

    monitoring_apps =
      Enum.map(Catalog.applications(), fn %{
                                            name: name,
                                            replica_ports: replica_ports,
                                            language: language,
                                            monitoring: monitoring,
                                            replicas: replicas,
                                            deploy_rollback_timeout_ms:
                                              deploy_rollback_timeout_ms,
                                            deploy_schedule_interval_ms:
                                              deploy_schedule_interval_ms
                                          } = app_config ->
        readiness = Map.get(app_config, :readiness, %Foundation.Yaml.Readiness{})
        liveness = Map.get(app_config, :liveness)

        # Sorted by uptime, oldest first, instead of Monitor.list/0's order, which Erlang
        # does not promise is by start time
        children =
          (deployed_monitored_apps[name] || [])
          |> Enum.map(&update_monitored_app_name(&1, monitoring))
          |> Enum.sort_by(&instance_started_at/1, {:asc, DateTime})

        config = Catalog.config(name)

        {last_ghosted_version, last_ghosted_at} =
          case ghosted_version_list(name) do
            [] -> {"-/-", nil}
            [latest | _] -> {latest.version, deployed_at(latest)}
          end

        versions =
          name
          |> history_version_list([])
          |> Enum.map(& &1.version)
          |> Enum.uniq()
          |> Enum.take(@manual_version_max_list)

        current_config = %{
          last_ghosted_version: last_ghosted_version,
          last_ghosted_at: last_ghosted_at,
          mode: config.mode,
          manual_version: config.manual_version,
          versions: versions
        }

        %Catalog.Certificate{certificate_pem: certificate_pem} = Catalog.certificate(name)

        certificates =
          case PublicKey.decode_pem(certificate_pem) do
            %PublicKey{} = decoded_pk -> [decoded_pk]
            _ -> []
          end

        %Status{
          name: name,
          ports: replica_ports,
          language: language,
          replicas: replicas,
          deploy_rollback_timeout_ms: deploy_rollback_timeout_ms,
          deploy_schedule_interval_ms: deploy_schedule_interval_ms,
          status: :running,
          config: current_config,
          children: children,
          monitoring: monitoring,
          certificates: certificates,
          readiness: readiness,
          liveness: liveness
        }
      end)

    new_monitoring = [deployex] ++ monitoring_apps

    Phoenix.PubSub.broadcast(
      Deployer.PubSub,
      @apps_data_updated_topic,
      {:monitoring_app_updated, Node.self(), new_monitoring}
    )

    {:noreply, %{state | monitoring: new_monitoring}}
  end

  ### ==========================================================================
  ### Callback Deployer.Status.Adapter functions
  ### ==========================================================================

  @impl true
  def monitoring(name \\ __MODULE__) do
    Common.call_gen_server(name, :monitoring)
  end

  @impl true
  def subscribe, do: Phoenix.PubSub.subscribe(Deployer.PubSub, @apps_data_updated_topic)

  @impl true
  def current_version(sname) do
    current_version_map(sname).version
  end

  @impl true
  def current_version_map(nil), do: %Catalog.Version{}

  def current_version_map(sname) do
    %{name: name} = Catalog.node_info(sname)

    name
    |> Catalog.versions(sname: sname)
    |> Enum.at(0)
    |> case do
      nil ->
        %Catalog.Version{}

      version ->
        version
    end
  end

  @impl true
  def set_current_version_map(sname, release, attrs) do
    %{name: name} = Catalog.node_info(sname)

    params = %Catalog.Version{
      version: release.version,
      hash: release.hash,
      checksum: Map.get(release, :checksum),
      signed_at: Map.get(release, :signed_at),
      pre_commands: release.pre_commands,
      # A release map built by a version without the field
      hot_upgrade_config_change: Map.get(release, :hot_upgrade_config_change),
      from_version: Keyword.get(attrs, :from_version),
      sname: sname,
      name: name,
      deployment: Keyword.get(attrs, :deployment),
      inserted_at: NaiveDateTime.utc_now()
    }

    Catalog.add_version(params)
  end

  @impl true
  def add_ghosted_version(%{name: name} = version) do
    version |> Catalog.add_ghosted_version() |> broadcast_ghosted_versions(name)
  end

  # Newest first. The catalog lists the files in directory order, so its head can be any version
  @impl true
  def ghosted_version_list(name) do
    name
    |> Catalog.ghosted_versions()
    |> Enum.sort_by(&(&1.inserted_at || ~N[0000-01-01 00:00:00]), {:desc, NaiveDateTime})
  end

  @impl true
  def remove_ghosted_version(name, version) do
    name |> Catalog.remove_ghosted_version(version) |> broadcast_ghosted_versions(name)
  end

  @impl true
  def clear_ghosted_versions(name) do
    name |> Catalog.clear_ghosted_versions() |> broadcast_ghosted_versions(name)
  end

  @impl true
  def subscribe_ghosted_versions(name),
    do: Phoenix.PubSub.subscribe(Deployer.PubSub, ghosted_versions_topic(name))

  @impl true
  def history_version_list(name, options), do: Catalog.versions(name, options)

  @impl true
  def list_installed_apps(name) do
    case File.ls("#{Catalog.service_path(name)}") do
      {:ok, list} ->
        list

      _ ->
        []
    end
  end

  @impl true
  def update(nil), do: :ok

  def update(sname) do
    # Remove previous path
    sname
    |> Catalog.previous_path()
    |> File.rm_rf()

    # Move current to previous and new to current
    File.rename(Catalog.current_path(sname), Catalog.previous_path(sname))
    File.rename(Catalog.new_path(sname), Catalog.current_path(sname))
    :ok
  end

  @impl true
  def set_mode(module \\ __MODULE__, name, mode, version) when mode in [:manual, :automatic] do
    Common.call_gen_server(module, {:set_mode, name, mode, version})
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  # Anything holding a copy of the ghosted list has to hear about a change, the engine worker
  # consults its own copy on every deployment check. The node is carried in the message so a
  # subscriber can tell whose list changed, the storage is local to each DeployEx instance
  defp broadcast_ghosted_versions({:ok, ghosted_version_list} = result, name) do
    Phoenix.PubSub.broadcast(
      Deployer.PubSub,
      ghosted_versions_topic(name),
      {:ghosted_versions_updated, Node.self(), name, ghosted_version_list}
    )

    result
  end

  defp ghosted_versions_topic(name), do: "#{@ghosted_versions_topic}::#{name}"

  defp do_set_mode(name, :automatic = mode, _version) do
    config = Catalog.config(name)
    Catalog.config_update(name, %{config | mode: mode})
  end

  defp do_set_mode(name, :manual = mode, version) do
    versions = history_version_list(name, [])

    Catalog.config_update(name, %Catalog.Config{
      mode: mode,
      manual_version: Enum.find(versions, &(&1.version == version))
    })
  end

  defp update_deployex_app do
    name = "deployex"

    check_otp_deployex = fn ->
      if Node.list() != [], do: :connected, else: :not_connected
    end

    uptime = Common.uptime_to_string(Application.get_env(:foundation, :booted_at))

    deployex_latest_release = Github.Release.latest_release()

    certificates =
      case mtls_certificate() do
        nil -> []
        certificate -> [certificate]
      end

    node = Node.self()

    %Status{
      name: name,
      sname: name,
      node: Node.self(),
      ports: [
        %{
          key: "PORT",
          base: Application.get_env(:deployex_web, DeployexWeb.Endpoint)[:http][:port]
        }
      ],
      urls: node_urls(node, true),
      replicas: 1,
      deploy_rollback_timeout_ms: 0,
      deploy_schedule_interval_ms: 0,
      version: current_version(name),
      otp: check_otp_deployex.(),
      tls: mtls_certificate(),
      last_deployment: current_version_map(name).deployment,
      status: :running,
      uptime: uptime,
      started_at: deployex_started_at(),
      resources: Deployer.Resources.get(name),
      latest_release: deployex_latest_release,
      monitoring: Application.get_env(:foundation, :monitoring),
      certificates: certificates,
      otp_version: node_otp_version(node, true),
      elixir_version: node_elixir_version(node, true),
      phoenix_version: node_phoenix_version(node, true),
      db_version: node_db_version(node, true)
    }
  end

  # A monitor state written before a relup has no started_at until its next update, so
  # sort it as the newest instead of crashing DateTime's comparison on a nil
  defp instance_started_at(%{started_at: %DateTime{} = started_at}), do: started_at
  defp instance_started_at(_app_status), do: ~U[9999-12-31 23:59:59Z]

  defp update_monitored_app_name(
         %{name: name, sname: sname, language: language, node: node},
         monitoring
       ) do
    %{
      status: status,
      crash_restart_count: crash_restart_count,
      force_restart_count: force_restart_count,
      start_time: start_time,
      ports: ports
    } = monitor_state = Monitor.state(sname)

    # A language with no node at all has nothing to connect to and nothing to warn about:
    # the dashboard's "cannot connect over OTP" is for a node DeployEx expected to reach and
    # could not. non_beam_distribution_env: true is the exception - it hands a non-BEAM
    # process the same cookie and node name a BEAM one would get, precisely so it can join
    # OTP distribution on its own, so there is something to connect to after all. Only the
    # connection itself is checked, with the same Node.connect/1 as for a BEAM node: nothing
    # here calls into the process over RPC, since a non-BEAM node has nothing to answer it
    check_otp_monitored_app =
      if Language.adapter_for(language).otp_distribution_supported?() or
           monitor_state.non_beam_distribution_env do
        fn
          node, :running ->
            case Deployer.HotUpgrade.connect(node) do
              {:ok, _} -> :connected
              _ -> :not_connected
            end

          _node, _deployment ->
            :not_connected
        end
      else
        fn _node, _deployment -> nil end
      end

    # A hot upgrade's pre_commands run while the instance runs, so it stays connected
    otp =
      check_otp_monitored_app.(
        node,
        if(Monitor.serving?(monitor_state), do: :running, else: status)
      )

    version_map = current_version_map(sname)

    %Status{
      name: name,
      sname: sname,
      node: node,
      ports: ports,
      urls: node_urls(node, otp == :connected),
      version: current_version(sname),
      otp: otp,
      tls: mtls_certificate(),
      last_deployment: version_map.deployment,
      status: status,
      failed_pre_commands: failed_pre_commands(monitor_state),
      crash_restart_count: crash_restart_count,
      force_restart_count: force_restart_count,
      # A monitor state written before a relup has no restart history until its next update
      watchdog_restart_count: Map.get(monitor_state, :watchdog_restart_count, 0),
      liveness_restart_count: Map.get(monitor_state, :liveness_restart_count, 0),
      restarts: Map.get(monitor_state, :restarts, []),
      uptime: Common.uptime_to_string(start_time),
      # A monitor state written before a relup has no started_at until its next update
      started_at: Map.get(monitor_state, :started_at),
      deployed_at: deployed_at(version_map),
      last_crash_at: Map.get(monitor_state, :last_crash_at),
      resources: Deployer.Resources.get(sname),
      language: language,
      monitoring: monitoring,
      otp_version: node_otp_version(node, otp == :connected),
      elixir_version: node_elixir_version(node, otp == :connected),
      phoenix_version: node_phoenix_version(node, otp == :connected),
      db_version: node_db_version(node, otp == :connected),
      logo: node_logo(node, otp == :connected, name)
    }
  end

  # The catalog writes inserted_at in UTC when the version becomes current or ghosted
  defp deployed_at(%{inserted_at: %NaiveDateTime{} = inserted_at}),
    do: DateTime.from_naive!(inserted_at, "Etc/UTC") |> DateTime.truncate(:second)

  defp deployed_at(_version_map), do: nil

  # Read again every hour, so the days to its expiry stay current while the process runs
  defp mtls_certificate do
    now = System.monotonic_time(:second)

    case Process.get(:mtls_certificate) do
      {value, read_at} when now - read_at < @mtls_certificate_refresh_seconds ->
        value

      _stale ->
        value = Common.mtls_certificate()
        Process.put(:mtls_certificate, {value, now})
        value
    end
  end

  defmacrop cache_in_process(key, do: block) do
    quote do
      case Process.get(unquote(key), :not_available_yet) do
        :not_available_yet ->
          case unquote(block) do
            {:ok, value} ->
              Process.put(unquote(key), value)
              value

            _ ->
              nil
          end

        value ->
          value
      end
    end
  end

  # The monitor keeps the failed pre_commands while it retries them, and drops them once they pass
  defp failed_pre_commands(%{status: :pre_commands} = monitor_state),
    do: Map.get(monitor_state, :reported_pre_commands, [])

  defp failed_pre_commands(_monitor_state), do: []

  # Converted once, since the offset between monotonic and wall clock time can move
  defp deployex_started_at do
    case Process.get(:deployex_started_at) do
      nil ->
        started_at = Common.monotonic_to_utc(:erlang.system_info(:start_time))
        Process.put(:deployex_started_at, started_at)
        started_at

      started_at ->
        started_at
    end
  end

  # The cache is dropped as soon as the node stops answering, so a redeployment that changes the
  # served address, or the OTP/Elixir/Phoenix/DB version, is picked up instead of the previous
  # one being reported for the new release
  defp node_urls(node, false) do
    Process.delete({node, :urls})
    []
  end

  defp node_urls(node, true) do
    cache_in_process({node, :urls}) do
      case Endpoints.urls(node) do
        {:ok, []} -> {:error, nil}
        other -> other
      end
    end || []
  end

  defp node_otp_version(node, false) do
    Process.delete({node, :otp})
    nil
  end

  defp node_otp_version(node, true) do
    cache_in_process({node, :otp}) do
      Versions.otp_version(node)
    end
  end

  defp node_elixir_version(node, false) do
    Process.delete({node, :elixir})
    nil
  end

  defp node_elixir_version(node, true) do
    cache_in_process({node, :elixir}) do
      Versions.elixir_version(node)
    end
  end

  defp node_phoenix_version(node, false) do
    Process.delete({node, :phoenix})
    nil
  end

  defp node_phoenix_version(node, true) do
    cache_in_process({node, :phoenix}) do
      Versions.phoenix_version(node)
    end
  end

  defp node_db_version(node, false) do
    Process.delete({node, :db})
    nil
  end

  defp node_db_version(node, true) do
    cache_in_process({node, :db}) do
      Db.version(node)
    end
  end

  # The logo lookup always answers, so it does not go through cache_in_process:
  # the absence of a logo is cached like any other answer, which keeps every
  # application in an umbrella from being asked for a logo it does not have on
  # every refresh.
  defp node_logo(node, connected?, name) do
    if connected? do
      case Process.get({node, :logo}, :not_available_yet) do
        :not_available_yet ->
          {:ok, logo} = Logo.image(node, name)
          Process.put({node, :logo}, logo)
          logo

        logo ->
          logo
      end
    else
      Process.delete({node, :logo})
      nil
    end
  end
end
