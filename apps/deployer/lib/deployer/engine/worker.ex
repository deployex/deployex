defmodule Deployer.Engine.Worker do
  @moduledoc """
  A GenServer responsible for managing deployments when a new version is available in the `current.json` file.
  It ensures deployments occur sequentially and prevents new deployments while a previous one is still in progress.

  ## Architecture
  This module follows a specific architecture for deployment management. It translates the expected behavior
  for the Deployment server.

  ![Deployment Architecture](guides/static/deployment_architecture.png)

  ## Usage
  To start the server, use `Deployer.Engine.start_link/1` with appropriate options.
  """

  use GenServer
  require Logger

  alias Deployer.Engine
  alias Deployer.HotUpgrade
  alias Deployer.Lock
  alias Deployer.Monitor
  alias Deployer.Release
  alias Deployer.Status
  alias Foundation.Catalog
  alias Foundation.Common

  @type t :: %__MODULE__{
          replicas: non_neg_integer(),
          current: non_neg_integer(),
          name: String.t(),
          language: String.t(),
          env: list(),
          replica_ports: list(),
          available_ports: list(),
          ghosted_version_list: list(),
          deployments: map(),
          deployment_to_terminate: map(),
          deploy_rollback_timeout_ms: non_neg_integer(),
          deploy_schedule_interval_ms: non_neg_integer(),
          readiness: Foundation.Yaml.Readiness.t(),
          liveness: Foundation.Yaml.Liveness.t() | nil,
          secrets: Foundation.Yaml.Secrets.t() | nil,
          pending_pre_commands: map() | nil,
          non_beam_distribution_env: boolean()
        }

  defstruct replicas: 1,
            current: 1,
            name: "",
            language: "",
            env: [],
            replica_ports: [],
            available_ports: [],
            ghosted_version_list: [],
            deployments: %{},
            deployment_to_terminate: nil,
            deploy_rollback_timeout_ms: 0,
            deploy_schedule_interval_ms: 0,
            readiness: %Foundation.Yaml.Readiness{},
            liveness: nil,
            non_beam_distribution_env: false,
            secrets: nil,
            pending_pre_commands: nil,
            release_verification_error: nil

  @dialyzer {:nowarn_function, initialize_version: 1}

  # Crashes in a row, with no run in between, after which a hot upgrade stops waiting for the app
  @crash_loop_count 2

  ### ==========================================================================
  ### Callback functions
  ### ==========================================================================

  def start_link(%__MODULE__{name: name} = deployment) do
    GenServer.start_link(__MODULE__, deployment, name: String.to_atom(name))
  end

  @impl true
  def init(
        %__MODULE__{
          name: name,
          replica_ports: replica_ports,
          replicas: replicas,
          deploy_schedule_interval_ms: deploy_schedule_interval_ms
        } = state
      ) do
    Logger.info("Initializing Engine Server for #{name}")

    # A restart after a relup gets the start argument the old code built, without these fields
    state =
      state
      |> Map.put_new(:pending_pre_commands, nil)
      |> Map.put_new(:readiness, %Foundation.Yaml.Readiness{})
      |> Map.put_new(:liveness, nil)
      |> Map.put_new(:secrets, nil)

    # Subscribe before reading, in this order. A change made in between then arrives as a
    # message instead of being lost in the gap. Reading here is also what makes a restarted
    # worker current, the supervisor hands back the list captured when it was first started
    Status.subscribe_ghosted_versions(name)
    ghosted_version_list = Status.ghosted_version_list(name)

    schedule_new_deployment(deploy_schedule_interval_ms)

    check_installled_apps = fn
      [] ->
        {[], nil, [], %{}}

      installed_snames ->
        # A rolled back full deployment stays at the top of the history with its sname removed,
        # while the previous version keeps running
        ghosted_versions = Enum.map(ghosted_version_list, & &1.version)
        history = Status.history_version_list(name, [])
        versions = Map.new(installed_snames, &{&1, Status.current_version(&1)})

        current_version =
          history
          |> Enum.find(&(&1.sname in installed_snames))
          |> case do
            %Catalog.Version{version: version} -> version
            _ -> nil
          end

        # Split the installed snames by the current version
        {snames, other_snames} =
          Enum.split_with(installed_snames, fn sname ->
            with true <- current_version == versions[sname],
                 bin_path when bin_path != nil <- Catalog.bin_path(sname, :current) do
              true
            else
              _ -> false
            end
          end)

        newest = List.first(history)
        fallback = window_fallback(newest, snames, other_snames, history, ghosted_versions)

        if fallback do
          Logger.info(" # Keeping previous node: #{fallback} until the rollback window closes")

          previous =
            history
            |> Enum.map(& &1.sname)
            |> Enum.uniq()
            |> Enum.filter(&(&1 in other_snames and &1 != fallback))

          {kept, extra} = Enum.split(previous ++ List.delete(snames, newest.sname), replicas - 1)
          Enum.each((other_snames -- [fallback | previous]) ++ extra, &Catalog.cleanup/1)

          # In rollout order: an older version, then empty, then already upgraded
          {pending, upgraded} = Enum.split_with(kept, &(&1 in previous))
          empty = List.duplicate(nil, replicas - 1 - length(kept))

          # A monitor that outlived an engine worker restart still runs its sname
          stopped = Enum.reject(pending, &monitor_ports/1)

          {[newest.sname | pending ++ empty ++ upgraded], fallback, stopped, versions}
        else
          Enum.each(other_snames, &Catalog.cleanup/1)
          {snames, nil, [], versions}
        end
    end

    {snames, fallback, stopped, versions} =
      check_installled_apps.(Status.list_installed_apps(name))

    {deployments, deployment_to_terminate, available_ports} =
      build_deployments(replica_ports, replicas, {snames, versions}, fallback, stopped)

    deployments =
      mark_reopened_fall_back(deployments, {snames, versions}, fallback, ghosted_version_list)

    {:ok,
     %{
       state
       | deployments: deployments,
         deployment_to_terminate: deployment_to_terminate,
         ghosted_version_list: ghosted_version_list,
         available_ports: available_ports
     }}
  end

  @impl true
  def handle_info(:schedule, %__MODULE__{} = state) do
    # A worker that a relup could not suspend kept a state that an older version built
    state = upgrade_state(state)
    schedule_new_deployment(state.deploy_schedule_interval_ms)
    current_deployment = state.deployments[state.current]

    # The deployment that had the lock is over, however it ended
    if not deploying?(state) and Lock.held?(state.name), do: Lock.release(state.name)

    new_state =
      cond do
        current_deployment.state == :init ->
          # initialize_version can move current to the next instance
          instance = state.current
          state = initialize_version(state)

          deployments =
            Map.put(state.deployments, instance, %{
              state.deployments[instance]
              | state: :active
            })

          %{state | deployments: deployments}

        # A hot upgrade is waiting for its pre_commands, the reply decides what happens next
        state.pending_pre_commands != nil ->
          state

        true ->
          check_deployment(state)
      end

    {:noreply, new_state}
  end

  def handle_info(
        {:pre_commands_result, ref, result},
        %__MODULE__{pending_pre_commands: %{ref: ref} = pending} = state
      ) do
    {:noreply, pre_commands_outcome(state, pending, result)}
  end

  # The monitor took the request, so a timeout from now on means the pre_commands ran too long.
  # The timer starts again here, so time spent on busy replies does not shorten the run
  def handle_info(
        {:pre_commands_started, ref},
        %__MODULE__{pending_pre_commands: %{ref: ref, id: id} = pending} = state
      ) do
    Process.cancel_timer(pending.timer_ref)

    receive do
      {:pre_commands_timeout, ^id} -> :ok
    after
      0 -> :ok
    end

    timer_ref = Process.send_after(self(), {:pre_commands_timeout, id}, pending.timeout)
    pending = Map.merge(pending, %{started: true, timer_ref: timer_ref})

    {:noreply, %{state | pending_pre_commands: pending}}
  end

  def handle_info(
        {:pre_commands_timeout, id},
        %__MODULE__{pending_pre_commands: %{id: id} = pending} = state
      ) do
    {:noreply, pre_commands_outcome(state, pending, :timeout)}
  end

  def handle_info(
        {:pre_commands_retry, id},
        %__MODULE__{pending_pre_commands: %{id: id} = pending} = state
      ) do
    {:noreply, retry_pre_commands(state, pending)}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %__MODULE__{pending_pre_commands: %{ref: ref} = pending} = state
      ) do
    {:noreply, pre_commands_outcome(state, pending, {:monitor_exit, reason})}
  end

  # A reply, a timeout or a retry for a request that is no longer pending
  def handle_info({:pre_commands_started, _ref}, state), do: {:noreply, state}
  def handle_info({:pre_commands_result, _ref, _result}, state), do: {:noreply, state}
  def handle_info({:pre_commands_timeout, _id}, state), do: {:noreply, state}
  def handle_info({:pre_commands_retry, _id}, state), do: {:noreply, state}

  # A monitor ref that code of the previous version set up and dropped during a relup
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  # Only a change on this node matters, the ghosted list is stored by the DeployEx instance
  # that owns the application
  def handle_info(
        {:ghosted_versions_updated, source_node, _name, ghosted_version_list},
        %__MODULE__{} = state
      )
      when source_node == node() do
    {:noreply, %{state | ghosted_version_list: ghosted_version_list}}
  end

  def handle_info({:ghosted_versions_updated, _source_node, _name, _list}, state) do
    {:noreply, state}
  end

  def handle_info(
        {:timeout_rollback, instance, sname},
        %{name: name, deployments: deployments, deployment_to_terminate: deployment_to_terminate} =
          state
      ) do
    current_deployment = state.deployments[state.current]

    # A running report handled first cleared the timer. A timeout or cancel queued behind it has
    # nothing to roll back
    state =
      if instance == state.current and sname == current_deployment.sname and
           current_deployment.timer_ref != nil do
        sname = current_deployment.sname
        ports = current_deployment.ports
        version_map = Status.current_version_map(sname)
        fall_back? = Map.get(current_deployment, :fall_back?, false)

        if fall_back? do
          Logger.warning(
            "The instance: #{instance} sname: #{sname} ports: #{inspect(ports)} is not stable, keeping fallback version #{version_map.version} for the next try"
          )
        else
          Logger.warning(
            "The instance: #{instance} sname: #{sname} ports: #{inspect(ports)} is not stable, ghosting version"
          )
        end

        Monitor.stop_service(name, sname)
        Catalog.cleanup(sname)

        # A fallback that fails is not ghosted, so this host keeps a version to go back to. The
        # failed try is reported as a deployment that did not complete
        new_list =
          if fall_back? do
            notify_fall_back_failed(sname, version_map.version)
            state.ghosted_version_list
          else
            ghost_version(name, sname, version_map)
          end

        # Return deployment to the current one. When the rollback timer was
        # armed by the initial boot there is no previous deployment to return
        # to, so reset the instance to an empty deployment
        deployments =
          Map.put(deployments, state.current, deployment_to_terminate || %Engine.Deployment{})

        # Instances that a restart in a window kept stopped serve again now
        start_stopped_instances(%{
          state
          | deployments: deployments,
            deployment_to_terminate: nil,
            ghosted_version_list: new_list,
            available_ports: ports
        })
      else
        if instance == state.current and sname == current_deployment.sname do
          Logger.warning(
            "The rollback window of sname: #{sname} closed before its timeout was handled, keeping it"
          )
        end

        # Ignore because the expiration is not for the current deployment, or its window closed
        state
      end

    {:noreply, state}
  end

  @impl true
  # Ends the deployment that holds the lock, the way a deployment that did not get to run
  # in time ends. One that does not hold it is the start of this host, which is left alone
  def handle_cast(:cancel_deployment, %__MODULE__{} = state) do
    current_deployment = state.deployments[state.current]

    new_state =
      cond do
        not Lock.held?(state.name) ->
          state

        current_deployment.timer_ref ->
          Logger.warning(
            "Deployment of #{state.name} cancelled at sname: #{current_deployment.sname}"
          )

          Process.cancel_timer(current_deployment.timer_ref)
          send(self(), {:timeout_rollback, state.current, current_deployment.sname})
          state

        # The new instance never started, the old one is still running: nothing to roll back,
        # only the pre-commands request and the lock are given up
        state.pending_pre_commands ->
          Logger.warning(
            "Deployment of #{state.name} cancelled at sname: #{state.pending_pre_commands.sname}"
          )

          abandon_pending_pre_commands(state)

        true ->
          state
      end

    {:noreply, new_state}
  end

  def handle_cast(:restart_deployments, %__MODULE__{} = state) do
    {:noreply, state |> abandon_pending_pre_commands() |> do_restart_deployments()}
  end

  def handle_cast(
        {:updated_state_values, %{replicas: new_replicas}},
        %__MODULE__{replicas: current_replicas} = state
      )
      when new_replicas > current_replicas do
    Logger.warning("Adding new replicas for #{state.name}")

    # Check the available port between the old set and the new set.
    all_ports =
      Enum.with_index(0..new_replicas, fn _instance, index ->
        Enum.shuffle(build_ports_by_index(state.replica_ports, index))
      end)

    # The previous version of an open window still runs on its ports
    used_ports =
      Enum.map(state.deployments, fn {_instance, %Engine.Deployment{ports: ports}} -> ports end) ++
        [state.available_ports | previous_ports(state)]

    available_ports =
      MapSet.difference(
        MapSet.new(all_ports, &Enum.sort_by(&1, fn m -> m.key end)),
        MapSet.new(used_ports, &Enum.sort_by(&1, fn m -> m.key end))
      )
      |> MapSet.to_list()

    next_instance = current_replicas + 1

    {new_deployments, _available_ports} =
      Enum.reduce(
        next_instance..new_replicas,
        {state.deployments, available_ports},
        fn instance, {deployments, available_ports} ->
          case available_ports do
            [ports | rest] ->
              {Map.put(deployments, instance, %Engine.Deployment{ports: ports}), rest}

            _ ->
              {Map.put(deployments, instance, %Engine.Deployment{ports: []}), []}
          end
        end
      )

    # The rollout stays on its instance, with its window or pending request. It reaches the new
    # instances in order, or once it is idle, as check_deployment/1 moves to an empty instance
    {:noreply, %{state | deployments: new_deployments, replicas: new_replicas}}
  end

  def handle_cast(
        {:updated_state_values, %{replicas: new_replicas}},
        %__MODULE__{replicas: current_replicas} = state
      ) do
    Logger.warning("Removing replicas for #{state.name}")

    state =
      case Map.get(state, :pending_pre_commands) do
        %{instance: instance} when instance > new_replicas -> abandon_pending_pre_commands(state)
        _pending -> state
      end

    state = if state.current > new_replicas, do: close_removed_window(state), else: state

    new_deployments =
      Enum.reduce(1..current_replicas, state.deployments, fn instance, deployments ->
        if instance <= new_replicas do
          deployments
        else
          terminate_node(state, deployments[instance])
          Map.delete(deployments, instance)
        end
      end)

    # An instance that stays keeps the rollout, with its window or pending request, on it.
    # The instances before it are done, so a removed one hands the rollout back to 1
    current = if state.current <= new_replicas, do: state.current, else: 1

    {:noreply,
     %{
       state
       | deployments: new_deployments,
         replicas: new_replicas,
         current: current
     }}
  end

  def handle_cast({:updated_state_values, %{replica_ports: replica_ports}}, %__MODULE__{} = state) do
    Logger.warning("Updating replica ports for #{state.name}")

    {:noreply,
     state
     |> abandon_pending_pre_commands()
     |> Map.put(:replica_ports, replica_ports)
     |> do_restart_deployments()}
  end

  def handle_cast({:updated_state_values, values}, %__MODULE__{} = state) do
    {:noreply, struct(state, values)}
  end

  def handle_cast(
        {:application_running, sname},
        %__MODULE__{} = state
      ) do
    current_deployment = state.deployments[state.current]

    state =
      if sname == current_deployment.sname do
        # deploying? is set where a version is put into service, by a full deployment and by
        # the start up path, so it is what says this report completes one. A crash restart and
        # a restart asked for from the UI find it false and are not announced as a deployment
        application_running(state, sname, complete?: current_deployment.deploying?)
      else
        Logger.warning(
          "Received sname: #{sname} that doesn't match the expected one: #{state.current} sname: #{current_deployment.sname}"
        )

        state
      end

    {:noreply, state}
  end

  # A state from an older version gets the fields it lacks on a relup
  @impl true
  def code_change(_old_vsn, state, _extra), do: {:ok, upgrade_state(state)}

  ### ==========================================================================
  ### Public API
  ### ==========================================================================

  @doc """
  Notifies the server that a specific application sname is now running.

  ## Examples

      iex> Deployer.Engine.notify_application_running(sname)
      :ok
  """
  @spec notify_application_running(sname :: String.t()) :: :ok
  def notify_application_running(sname) do
    case Catalog.node_info(sname) do
      %{name: name} ->
        name
        |> String.to_existing_atom()
        |> GenServer.cast({:application_running, sname})

      _ ->
        :ok
    end
  end

  @doc """
  Update application state values that are upgradable. All values MUST be updated individually

  - language
  - env
  - deploy_rollback_timeout_ms
  - deploy_schedule_interval_ms
  - readiness
  - secrets
  - replica_ports
  - replicas

  ## Examples

      iex> Deployer.Engine.updated_state_values("myapp", %{language: language})
      :ok
  """
  @spec updated_state_values(name :: String.t(), values :: map()) :: :ok
  def updated_state_values(name, values) do
    name
    |> String.to_existing_atom()
    |> GenServer.cast({:updated_state_values, values})
  end

  @doc """
  Force the deployment restart, which will redeploy nodes for the application.

  ## Examples

      iex> Deployer.Engine.Worker.restart_deployments("myapp")
      :ok
  """
  @spec restart_deployments(name :: String.t()) :: :ok
  def restart_deployments(name) do
    name
    |> String.to_existing_atom()
    |> GenServer.cast(:restart_deployments)
  end

  @doc """
  Ends the deployment that is in progress for the application, when it holds the deployment
  lock: the instance returns to the version it had and the version it was moving to is
  ghosted on this host. See `Deployer.Lock`.

  ## Examples

      iex> Deployer.Engine.Worker.cancel_deployment("myapp")
      :ok
  """
  @spec cancel_deployment(name :: String.t()) :: :ok
  def cancel_deployment(name) do
    name
    |> String.to_existing_atom()
    |> GenServer.cast(:cancel_deployment)
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  # A window is open, or a hot upgrade waits for its pre_commands
  defp deploying?(state) do
    Map.get(state, :pending_pre_commands) != nil or
      Enum.any?(state.deployments, fn {_instance, deployment} -> deployment.timer_ref != nil end)
  end

  defp schedule_new_deployment(timeout), do: Process.send_after(self(), :schedule, timeout)

  # A hot upgrade keeps the OS process of the application, so the secrets the new version
  # reads are put in the environment of the running node before its configuration is
  # resolved. When that fails the upgrade goes on with the secrets the node already has: a
  # release that needs a new one then fails to resolve its configuration and is not installed
  defp refresh_secrets(state, sname) do
    with %{} <- Map.get(state, :secrets),
         {:error, reason} <- Monitor.refresh_secrets(sname) do
      Logger.warning(
        "Could not refresh the secrets of sname: #{sname} for its hot upgrade, it keeps " <>
          "the ones it has, reason: #{inspect(reason)}"
      )
    end

    :ok
  end

  # Only a release that asks for it in current.json gets config_change/3 forced. A release map
  # built by a version without the field does not ask
  defp config_change?(release), do: Map.get(release, :hot_upgrade_config_change) == true

  # An older version built the state without pending_pre_commands, readiness, liveness or secrets, or
  # deployments without a field
  defp upgrade_state(state) do
    state
    |> Map.put_new(:pending_pre_commands, nil)
    |> Map.put_new(:readiness, %Foundation.Yaml.Readiness{})
    |> Map.put_new(:liveness, nil)
    |> Map.put_new(:secrets, nil)
    |> Map.put_new(:release_verification_error, nil)
    |> Map.update!(
      :deployments,
      &Map.new(&1, fn {i, deployment} -> {i, upgrade_deployment(deployment)} end)
    )
    |> Map.update!(:deployment_to_terminate, &upgrade_deployment/1)
  end

  defp upgrade_deployment(nil), do: nil

  defp upgrade_deployment(%{sname: sname} = deployment) do
    deployment
    |> Map.put_new_lazy(:version, fn -> sname && Status.current_version(sname) end)
    |> Map.put_new(:fall_back?, false)
  end

  defp build_ports_by_index(replica_ports, index) do
    Enum.map(replica_ports, fn port -> %{port | base: port.base + index} end)
  end

  # The newest history entry is a full deployment that is installed and not ghosted, so a restart
  # may have cut its rollback window short. The newest sname of another version stays to return to
  defp window_fallback(
         %Catalog.Version{deployment: :full_deployment, sname: sname, version: version},
         snames,
         other_snames,
         history,
         ghosted_versions
       ) do
    if sname in snames and version not in ghosted_versions do
      history |> Enum.map(& &1.sname) |> Enum.find(&(&1 in other_snames))
    end
  end

  defp window_fallback(_newest, _snames, _other_snames, _history, _ghosted_versions), do: nil

  # A monitor that outlived an engine worker restart keeps the ports it runs the app on, which
  # full deployments rotate. The other instances and the spare set take the sets nobody holds
  defp build_deployments(replica_ports, replicas, {snames, versions}, fallback, stopped) do
    held_ports = Enum.map(snames, &monitor_ports/1)
    fallback_ports = monitor_ports(fallback)
    held = [fallback_ports | held_ports] |> Enum.reject(&is_nil/1) |> MapSet.new(&sort_ports/1)

    free_ports =
      0..replicas
      |> Enum.map(&build_ports_by_index(replica_ports, &1))
      |> Enum.reject(&MapSet.member?(held, sort_ports(&1)))

    {deployments, free_ports} =
      Enum.reduce(1..replicas, {%{}, free_ports}, fn instance, {deployments, free_ports} ->
        {ports, free_ports} =
          case Enum.at(held_ports, instance - 1) do
            nil -> take_ports(free_ports)
            ports -> {ports, free_ports}
          end

        sname = Enum.at(snames, instance - 1)

        deployment = %Engine.Deployment{
          sname: sname,
          version: versions[sname],
          ports: ports,
          state: deployment_state(sname, instance, fallback, stopped)
        }

        {Map.put(deployments, instance, deployment), free_ports}
      end)

    # The fallback takes the spare set, as the previous deployment holds a set during a window
    {deployment_to_terminate, free_ports} =
      case {fallback, fallback_ports} do
        {nil, _ports} ->
          {nil, free_ports}

        {sname, nil} ->
          {ports, free_ports} = take_ports(free_ports)
          {fallback_deployment(sname, versions[sname], ports), free_ports}

        {sname, ports} ->
          {fallback_deployment(sname, versions[sname], ports), free_ports}
      end

    {available_ports, _free_ports} = take_ports(free_ports)
    {deployments, deployment_to_terminate, available_ports}
  end

  defp fallback_deployment(sname, version, ports),
    do: %Engine.Deployment{sname: sname, version: version, ports: ports, state: :active}

  # A restart in the window of a fallback reopens it as one: the version kept to return to is
  # ghosted, and another instance runs the version of the window
  defp mark_reopened_fall_back(deployments, {[window | others], versions}, fallback, ghosted_list)
       when fallback != nil do
    ghosted = Enum.map(ghosted_list, & &1.version)
    others_run_window? = Enum.any?(others, &(&1 != nil and versions[&1] == versions[window]))

    if versions[fallback] in ghosted and others_run_window?,
      do: put_in(deployments[1].fall_back?, true),
      else: deployments
  end

  defp mark_reopened_fall_back(deployments, _snames, _fallback, _ghosted_list), do: deployments

  # With a fallback, the other instances on a sname are past their start up, as in an
  # uninterrupted window, and an empty one waits for the rollout. Those on an older version with
  # no monitor stay stopped, so no report moves the rollout on
  defp deployment_state(sname, instance, fallback, stopped) do
    cond do
      sname in stopped -> :stopped
      fallback && instance > 1 && sname != nil -> :active
      true -> :init
    end
  end

  defp monitor_ports(nil), do: nil

  defp monitor_ports(sname) do
    case Monitor.state(sname) do
      %Monitor{sname: ^sname, ports: ports} -> ports
      _state -> nil
    end
  end

  defp take_ports([ports | rest]), do: {ports, rest}
  defp take_ports([]), do: {[], []}

  defp sort_ports(ports), do: Enum.sort_by(ports, & &1.key)

  # The previous version of an open window keeps running as its fallback, as on a DeployEx
  # restart. The next full deployment of the window's instance puts it back there and opens a
  # new window with it
  defp do_restart_deployments(
         %__MODULE__{deployments: deployments, replica_ports: replica_ports, replicas: replicas} =
           state
       ) do
    current_deployment = deployments[state.current]
    if current_deployment.timer_ref, do: Process.cancel_timer(current_deployment.timer_ref)

    # Concurrent: each instance's own Monitor.Application waits out that instance's graceful
    # shutdown independently, so fanning out here bounds the wait by the slowest instance
    # instead of their sum, one at a time
    deployments
    |> Enum.map(fn {_instance, deployment} ->
      Task.async(fn -> terminate_node(state, deployment) end)
    end)
    |> Task.await_many(:infinity)

    port_sets = Enum.map(0..replicas, &build_ports_by_index(replica_ports, &1))
    {deployment_to_terminate, port_sets} = keep_previous_deployment(state, port_sets)

    new_deployments =
      Map.new(1..replicas, fn instance ->
        {instance, %Engine.Deployment{ports: Enum.at(port_sets, instance - 1, [])}}
      end)

    %{
      state
      | deployments: new_deployments,
        available_ports: Enum.at(port_sets, replicas, []),
        deployment_to_terminate: deployment_to_terminate
    }
  end

  # Catalog.cleanup is plain file I/O with no timeout of its own, so a stuck disk or a
  # hung network mount would otherwise block this task, and so Task.await_many below,
  # forever. Bounding it here lets a slow cleanup be skipped instead of deadlocking
  # every deploy and restart on this worker
  @cleanup_timeout_ms :timer.seconds(10)

  defp terminate_node(_state, %Engine.Deployment{sname: nil}), do: :ok

  defp terminate_node(state, %Engine.Deployment{sname: sname} = deployment) do
    Logger.info(" # Terminating node: #{sname}")
    Foundation.Notifications.notify("deployment_shutdown", %{node: node(), sname: sname})
    if deployment.state != :stopped, do: Monitor.stop_service(state.name, sname)

    task = Task.async(Catalog, :cleanup, [sname])

    case Task.yield(task, @cleanup_timeout_ms) || Task.shutdown(task) do
      {:ok, _result} ->
        :ok

      nil ->
        Logger.warning(" # Catalog.cleanup timed out for #{sname}, leaving it for later")
        :ok
    end
  end

  defp previous_ports(%{deployment_to_terminate: %Engine.Deployment{ports: ports}}), do: [ports]
  defp previous_ports(_state), do: []

  # The previous version keeps its set, which no instance takes. After a replica_ports change
  # its set is not in the new config, so it starts again on the spare set of the new config
  defp keep_previous_deployment(%{deployment_to_terminate: nil}, port_sets), do: {nil, port_sets}

  defp keep_previous_deployment(%{deployment_to_terminate: previous} = state, port_sets) do
    Logger.info(" # Keeping previous node: #{previous.sname} until the rollback window closes")

    case Enum.find_index(port_sets, &(sort_ports(&1) == sort_ports(previous.ports))) do
      nil ->
        {ports, port_sets} = List.pop_at(port_sets, -1)
        previous = %{previous | ports: ports}

        if previous.state != :stopped do
          Monitor.stop_service(state.name, previous.sname)
          start_deployment(state, previous)
        end

        {previous, port_sets}

      index ->
        {previous, List.delete_at(port_sets, index)}
    end
  end

  # The instance of an open window is removed, so the window ends. Its previous version stops
  # with it and the ports it held become the spare set
  defp close_removed_window(state) do
    timer_ref = state.deployments[state.current].timer_ref
    if timer_ref, do: Process.cancel_timer(timer_ref)

    terminate_previous_deployment(state)
  end

  defp initialize_version(%{language: language, current: current, name: name, env: env} = state) do
    sname = state.deployments[current].sname
    ports = state.deployments[current].ports
    current_version = Status.current_version(sname)

    if sname != nil and current_version != nil do
      # The previous version serves while the window that a restart interrupted runs again, and
      # so do the instances already on the new version. Stopped ones on an older version wait
      previous = state.deployment_to_terminate

      if previous, do: start_window_deployments(state, previous)

      started =
        start_monitor_service!(%Monitor.Service{
          name: name,
          sname: sname,
          language: language,
          ports: ports,
          env: env,
          readiness: state.readiness,
          liveness: state.liveness,
          secrets: state.secrets,
          non_beam_distribution_env: state.non_beam_distribution_env
        })

      # A monitor that already runs the app does not report it running again, so a rollback
      # window would never close and would stop the app when it expires
      if started == :already_started and app_running?(sname) do
        Logger.info(" # Application sname: #{sname} is already running")
        state = terminate_previous_deployment(state)
        %{state | current: if(current == state.replicas, do: 1, else: current + 1)}
      else
        set_timeout_to_rollback(state, sname, current_version, ports)
      end
    else
      state
    end
  end

  # NOTE: The monitor may already be running when the engine worker is
  #       restarted by its supervisor, since monitors live in a separate
  #       supervision tree.
  defp start_monitor_service!(%Monitor.Service{} = service) do
    case Monitor.start_service(service) do
      {:ok, _pid} ->
        :started

      {:error, {:already_started, _pid}} ->
        Logger.warning("Monitor for sname: #{service.sname} is already running")
        :already_started
    end
  end

  # A hot upgrade's pre-commands show :pre_commands while the app runs. Start up ones have no pid
  defp app_running?(sname) do
    case Monitor.state(sname) do
      %Monitor{current_pid: pid, status: status}
      when is_pid(pid) and status in [:running, :pre_commands] ->
        true

      _state ->
        false
    end
  end

  defp start_window_deployments(%{current: current} = state, previous) do
    upgraded =
      for {instance, %{state: :active, sname: sname} = deployment} <- state.deployments,
          instance != current and sname != nil,
          do: deployment

    Enum.each([previous | upgraded], &start_deployment(state, &1))
  end

  defp start_stopped_instances(%{deployments: deployments} = state) do
    deployments =
      Map.new(deployments, fn
        {instance, %Engine.Deployment{state: :stopped} = deployment} ->
          start_deployment(state, deployment)
          {instance, %{deployment | state: :active}}

        instance_deployment ->
          instance_deployment
      end)

    %{state | deployments: deployments}
  end

  defp start_deployment(state, %Engine.Deployment{sname: sname, ports: ports}) do
    start_monitor_service!(%Monitor.Service{
      name: state.name,
      sname: sname,
      language: state.language,
      ports: ports,
      env: state.env,
      readiness: state.readiness,
      liveness: state.liveness,
      secrets: state.secrets,
      non_beam_distribution_env: state.non_beam_distribution_env
    })
  end

  defp waiting?(%Engine.Deployment{state: :stopped}), do: true
  defp waiting?(%Engine.Deployment{state: :init, sname: nil}), do: true
  defp waiting?(_deployment), do: false

  # The current instance runs: the window closes and the rollout moves to the next instance.
  # complete? says that the report completes a deployment, which is then announced
  defp application_running(state, sname, complete?: complete?) do
    current_deployment = state.deployments[state.current]

    # NOTE: The rollback timer may not be armed, e.g. when the monitor
    #       reports running right after an engine worker restart
    if current_deployment.timer_ref, do: Process.cancel_timer(current_deployment.timer_ref)

    if complete?, do: notify_deployment_complete(sname)

    # Whatever put the application there, it is running and the system has qualified it
    # as ready, which is the report itself. A crash restart and a restart asked for
    # from the UI reach here too, and this is the event that says so
    notify_application_ready(sname)

    # An app that comes back while its hot upgrade waits for it keeps the instance current,
    # so the upgrade goes on there
    new_instance =
      cond do
        match?(%{sname: ^sname}, Map.get(state, :pending_pre_commands)) -> state.current
        state.current == state.replicas -> 1
        true -> state.current + 1
      end

    state = terminate_previous_deployment(state)

    Logger.info(" # Moving to the next instance: #{new_instance}")

    # This report closed the window: the timer was cancelled above and the flag goes
    # with it, so a later report for the same deployment, e.g. after a crash restart,
    # is not taken for another one
    deployments =
      Map.put(
        state.deployments,
        state.current,
        Map.merge(current_deployment, %{timer_ref: nil, deploying?: false, fall_back?: false})
      )

    %{state | current: new_instance, deployments: deployments}
  end

  # The new version runs, so the window is over and the deployment kept to return to stops
  defp terminate_previous_deployment(%{deployment_to_terminate: nil} = state), do: state

  defp terminate_previous_deployment(%{deployment_to_terminate: previous} = state) do
    Logger.info(" # Terminating previous node: #{previous.sname}")
    if previous.state != :stopped, do: Monitor.stop_service(state.name, previous.sname)
    Catalog.cleanup(previous.sname)

    %{state | deployment_to_terminate: nil, available_ports: previous.ports}
  end

  # credo:disable-for-lines:1
  defp check_deployment(%{current: current, name: name} = state) do
    current_sname = state.deployments[current].sname
    current_version = current_sname && Status.current_version(current_sname)

    # The catalog has the version of the current instance, the others keep the one put into service
    state = put_in(state.deployments[current].version, current_version)

    release = Release.get_current_version_map(name)
    state = report_release_verification(state, release)
    target = target(state, release)
    stopped? = state.deployments[current].state == :stopped
    fall_back? = match?({:fall_back, _release, _ghosted}, target)

    deploy_application = fn %{version: release_version} = release ->
      new_sname = new_sname(name)

      release_info = %Deployer.Release{
        current_sname: current_sname,
        current_sname_current_path: Catalog.current_path(current_sname),
        current_sname_new_path: Catalog.new_path(current_sname),
        new_sname: new_sname,
        new_sname_new_path: Catalog.new_path(new_sname),
        current_version: current_version,
        release_version: release_version,
        checksum: Map.get(release, :checksum)
      }

      case Release.download_and_unpack(release_info) do
        {:ok, :full_deployment} ->
          full_deployment(state, new_sname, release)

        # A sname that a restart kept stopped has no node to upgrade. A fallback deploys fully, so
        # its failure goes through its window and does not ghost it
        {:ok, :hot_upgrade} when stopped? or fall_back? ->
          full_deployment(state, new_sname, release)

        {:ok, :hot_upgrade} ->
          request_hot_upgrade_pre_commands(state, current_sname, new_sname, release)

        # download_and_unpack/1 already provisioned new_sname's directories before it found
        # out the release could not be used - a release that never becomes downloadable or
        # unpackable is retried on every tick, so without this it leaks a full instance
        # directory, forever, on every single tick
        {:error, _reason} ->
          Catalog.cleanup(new_sname)
          state
      end
    end

    # Nothing to deploy any more, for a worker that was waiting for the lock
    if not leaves?(target, current_version) and not deploying?(state), do: Lock.release(name)

    cond do
      is_nil(current_version) and is_nil(release.version) ->
        Logger.warning("No versions set yet for #{name}")
        state

      leaves?(target, current_version) ->
        %{version: release_version} = release = target_release(target)
        version = current_version || "<no current set>"

        # An instance that runs nothing has nothing to keep in service meanwhile
        lock =
          if current_version do
            Lock.acquire(name, %{
              sname: current_sname,
              from_version: current_version,
              to_version: release_version,
              hold_ms: state.deploy_rollback_timeout_ms
            })
          else
            :ok
          end

        if lock == :ok do
          Logger.info(
            "Update is needed at sname: #{current_sname} from: #{version} to: #{release_version}"
          )

          new_state = deploy_application.(release)

          # A hot upgrade is over here, and so is a download that failed
          if not deploying?(new_state), do: Lock.release(name)

          # The engine worker rolls the instance back on its own, so it reports it once the deployment
          # starts and marks its window. A failed download leaves the state as it was
          if fall_back? and new_state != state do
            notify_deployment_rollback(name, current_sname, current_version, release_version)
            put_in(new_state.deployments[current].fall_back?, true)
          else
            new_state
          end
        else
          # Another DeployEx deploys this application, the next tick tries again
          state
        end

      # Up to date, a sname that a restart kept stopped starts as at start up
      stopped? ->
        put_in(state.deployments[current].state, :init)

      # An idle rollout moves on. An armed rollback timer means a running report is still due
      is_nil(state.deployments[current].timer_ref) ->
        move_to_next_instance(state, target)

      true ->
        state
    end
  end

  # What the instances move to. They follow current.json or a pin. When this host ghosted that
  # version, only the instances on a ghosted version leave it, for the newest version that another
  # instance runs, so the host stops running a version it found unstable
  # A release that does not verify is read again at every check, and refused each time. It
  # is reported once it was refused for the same reason at two checks in a row, and again
  # when the reason changes, not at each check. One check alone is not reported: current.json
  # and its signature are two uploads, and a check that falls between them reads a file and
  # a signature that do not belong together.
  defp report_release_verification(
         %{release_verification_error: nil} = state,
         %{verification_error: nil}
       ),
       do: state

  defp report_release_verification(
         %{release_verification_error: error} = state,
         %{verification_error: error}
       ),
       do: state

  defp report_release_verification(
         %{release_verification_error: reported} = state,
         %{verification_error: nil}
       ) do
    if is_atom(reported), do: Logger.info("The release of #{state.name} verifies again")
    %{state | release_verification_error: nil}
  end

  defp report_release_verification(
         %{release_verification_error: {:seen_once, reason}} = state,
         %{verification_error: reason}
       ) do
    message = Release.verification_error_message(reason)
    Logger.error("The release of #{state.name} was refused: #{message}")

    Foundation.Notifications.notify("release_verification_failed", %{
      node: node(),
      name: state.name,
      reason: reason,
      message: message
    })

    %{state | release_verification_error: reason}
  end

  defp report_release_verification(state, %{verification_error: reason}),
    do: %{state | release_verification_error: {:seen_once, reason}}

  defp target(_state, %{version: nil}), do: nil

  defp target(
         %{ghosted_version_list: ghosted_version_list} = state,
         %{version: version} = release
       ) do
    ghosted = Enum.map(ghosted_version_list, & &1.version)

    if version in ghosted, do: fall_back_target(state, ghosted), else: {:follow, release}
  end

  # The history is read only while an instance runs a ghosted version
  defp fall_back_target(%{name: name, deployments: deployments}, ghosted) do
    versions = for {_instance, %{version: version}} <- deployments, version != nil, do: version

    with true <- Enum.any?(versions, &(&1 in ghosted)),
         %Catalog.Version{} = entry <-
           Enum.find(
             Status.history_version_list(name, []),
             &(&1.version in versions and &1.version not in ghosted)
           ) do
      {:fall_back, Common.cast_schema_fields(entry, %Deployer.Release.Version{}), ghosted}
    else
      _no_fall_back -> nil
    end
  end

  defp target_release({:follow, release}), do: release
  defp target_release({:fall_back, release, _ghosted}), do: release

  # Whether an instance on this version leaves it for the target
  defp leaves?({:follow, %{version: target_version}}, version), do: version != target_version
  defp leaves?({:fall_back, _release, ghosted}, version), do: version in ghosted
  defp leaves?(nil, _version), do: false

  defp move_to_next_instance(state, target) do
    case next_instance_needing_work(state, target) do
      {:waiting, instance} ->
        Logger.info(" # Moving to the waiting instance: #{instance}")
        %{state | current: instance}

      {:off_target, instance} ->
        Logger.info(" # Moving to the instance on another version: #{instance}")
        %{state | current: instance}

      nil ->
        state
    end
  end

  # First an instance that waits, a sname that a restart kept stopped or an empty instance, then
  # an active one that leaves its version for the target
  defp next_instance_needing_work(state, target) do
    instances = Enum.reject(1..state.replicas, &(&1 == state.current))

    Enum.find_value(instances, &(waiting?(state.deployments[&1]) && {:waiting, &1})) ||
      Enum.find_value(
        instances,
        &(off_target?(state.deployments[&1], target) && {:off_target, &1})
      )
  end

  # An instance with no sname is active once the rollout visited it with nothing to start. It
  # leaves for a target that it follows, never for a fallback
  defp off_target?(%Engine.Deployment{state: :active, version: version}, target),
    do: leaves?(target, version)

  defp off_target?(_deployment, _target), do: false

  # The migrations run from the new version before install. The reply comes as a message, so a
  # long migration does not block the worker
  defp request_hot_upgrade_pre_commands(state, _sname, new_sname, %{pre_commands: []} = release),
    do: hot_upgrade(state, new_sname, release)

  defp request_hot_upgrade_pre_commands(state, sname, new_sname, release) do
    pending = %{instance: state.current, sname: sname, new_sname: new_sname, release: release}

    case Monitor.start_pre_commands(sname, release.pre_commands, :new) do
      {:ok, ref} ->
        # id stays for the whole request and keys its timers, ref changes on each retry. The
        # timeout is the value at request time, a later config change applies to the next one
        id = make_ref()
        timeout = state.deploy_rollback_timeout_ms
        timer_ref = Process.send_after(self(), {:pre_commands_timeout, id}, timeout)

        pending =
          Map.merge(pending, %{id: id, ref: ref, timer_ref: timer_ref, timeout: timeout})

        %{state | pending_pre_commands: pending}

      {:error, :not_running} ->
        monitor_gone(state, pending)
    end
  end

  # A busy monitor is asked again with the release already unpacked, within the same timeout.
  # Pre_commands that already ran are not sent again, the empty list only waits for the app
  defp retry_pre_commands(state, pending) do
    if state.deployments[state.current].sname == pending.sname do
      pre_commands = if pending[:ran], do: [], else: pending.release.pre_commands

      case Monitor.start_pre_commands(pending.sname, pre_commands, :new) do
        {:ok, ref} ->
          %{state | pending_pre_commands: Map.merge(pending, %{ref: ref, started: false})}

        {:error, :not_running} ->
          state |> clear_pending_pre_commands(pending) |> monitor_gone(pending)
      end
    else
      abandon_pending_pre_commands(state)
    end
  end

  # A busy reply keeps the request, and the same request is sent again after a schedule tick.
  # An app that keeps crashing would hold the fix back until the timeout, so it ends the wait
  defp pre_commands_outcome(state, pending, {:error, :busy}) do
    if crash_looping?(pending.sname) do
      pre_commands_outcome(state, pending, :crash_loop)
    else
      Logger.warning(
        "The monitor for sname: #{pending.sname} is busy or restarting, asking again"
      )

      schedule_pre_commands_retry(state, pending)
    end
  end

  # The pre_commands ran, then the app went down or restarts. The retry waits for the app
  defp pre_commands_outcome(state, pending, {:error, :app_down}) do
    Logger.warning(
      "The pre-commands at sname: #{pending.sname} ran, waiting for the app to run again"
    )

    schedule_pre_commands_retry(state, Map.put(pending, :ran, true))
  end

  # An outcome counts only while its instance is still the one being upgraded. Otherwise it is
  # dropped: a result means the command ended, and a timeout stops the command below
  defp pre_commands_outcome(state, pending, outcome) do
    if state.deployments[state.current].sname == pending.sname do
      state
      |> clear_pending_pre_commands(pending)
      |> apply_pre_commands_outcome(pending, outcome)
    else
      Logger.warning(
        "Dropping the pre-commands outcome for sname: #{pending.sname}, it is not current"
      )

      # A hung command would keep that monitor busy for every later request
      if outcome == :timeout, do: Monitor.cancel_pre_commands(pending.sname, pending.ref)

      Catalog.cleanup(pending.new_sname)
      clear_pending_pre_commands(state, pending)
    end
  end

  defp schedule_pre_commands_retry(state, pending) do
    Process.demonitor(pending.ref, [:flush])

    Process.send_after(
      self(),
      {:pre_commands_retry, pending.id},
      state.deploy_schedule_interval_ms
    )

    %{state | pending_pre_commands: pending}
  end

  # The version map can move on during a long migration, the next check deploys the new one
  defp apply_pre_commands_outcome(state, pending, {:ok, _pre_commands}) do
    target = target(state, Release.get_current_version_map(state.name))

    if target && target_release(target).version == pending.release.version do
      hot_upgrade(state, pending.new_sname, pending.release)
    else
      Logger.warning(
        "The version changed while the pre-commands ran for sname: #{pending.sname}, " <>
          "not installing #{pending.release.version}"
      )

      Catalog.cleanup(pending.new_sname)
      state
    end
  end

  # The monitor already logged which command failed
  defp apply_pre_commands_outcome(state, pending, {:error, _reason}),
    do: pre_commands_failed(state, pending)

  # The pre_commands ran but the app did not run again in time, so the release is deployed fully
  defp apply_pre_commands_outcome(state, %{ran: true} = pending, :timeout) do
    Logger.error(
      "The app at sname: #{pending.sname} did not run again within #{pending.timeout} ms " <>
        "after its pre-commands, deploying fully"
    )

    Monitor.cancel_pre_commands(pending.sname, pending.ref)
    full_deployment(state, pending.new_sname, pending.release)
  end

  defp apply_pre_commands_outcome(state, %{started: true} = pending, :timeout) do
    Logger.error(
      "Pre-commands at sname: #{pending.sname} did not finish within " <>
        "#{pending.timeout} ms, stopping them"
    )

    Monitor.cancel_pre_commands(pending.sname, pending.ref)
    pre_commands_failed(state, pending)
  end

  # The monitor did not take the request, so nothing needs a cancel
  defp apply_pre_commands_outcome(state, pending, :crash_loop) do
    Logger.error("The app at sname: #{pending.sname} keeps crashing, deploying fully")
    full_deployment(state, pending.new_sname, pending.release)
  end

  # The monitor never started the run, so no pre_command ran and the release is deployed fully.
  # The cancel stops a request that the monitor takes later
  defp apply_pre_commands_outcome(state, pending, :timeout) do
    Logger.error(
      "The monitor for sname: #{pending.sname} did not start the pre-commands within " <>
        "#{pending.timeout} ms, deploying fully"
    )

    Monitor.cancel_pre_commands(pending.sname, pending.ref)
    full_deployment(state, pending.new_sname, pending.release)
  end

  # The monitor was gone before the request reached it, or it exited during the run. Neither says
  # the release is bad, so it is deployed fully
  defp apply_pre_commands_outcome(state, pending, {:monitor_exit, :noproc}),
    do: monitor_gone(state, pending)

  defp apply_pre_commands_outcome(state, pending, {:monitor_exit, reason}) do
    Logger.error(
      "The monitor for sname: #{pending.sname} exited while running the pre-commands, " <>
        "reason: #{inspect(reason)}"
    )

    monitor_gone(state, pending)
  end

  # The monitor is gone or restarting, so a full deployment brings up a new supervised instance.
  # Both paths were unpacked, so the new sname is ready
  defp monitor_gone(state, %{sname: sname, new_sname: new_sname, release: release}) do
    Logger.warning("The monitor for sname: #{sname} is not running, deploying fully")
    full_deployment(state, new_sname, release)
  end

  # The monitor mirrors its state in ETS, so the read does not wait on the monitor
  defp crash_looping?(sname) do
    %Monitor{current_pid: pid, status: status, consecutive_crash_count: count} =
      Monitor.state(sname)

    (pid == nil or status != :running) and count >= @crash_loop_count
  end

  # A restart, an added replica, or a replica change that removes the instance, ends the request
  # without a ghost
  defp abandon_pending_pre_commands(state) do
    case Map.get(state, :pending_pre_commands) do
      nil -> state
      pending -> abandon_pending_pre_commands(state, pending)
    end
  end

  defp abandon_pending_pre_commands(state, pending) do
    Logger.warning("Dropping the pre-commands request for sname: #{pending.sname}")

    Monitor.cancel_pre_commands(pending.sname, pending.ref)
    Catalog.cleanup(pending.new_sname)
    clear_pending_pre_commands(state, pending)
  end

  defp clear_pending_pre_commands(state, %{ref: ref, timer_ref: timer_ref}) do
    Process.cancel_timer(timer_ref)
    Process.demonitor(ref, [:flush])

    %{state | pending_pre_commands: nil}
  end

  # Nothing is installed yet, so the release is ghosted like any other hot upgrade that fails
  # before install
  defp pre_commands_failed(state, %{sname: sname, new_sname: new_sname, release: release}) do
    handle_hot_upgrade_result(
      {:error, {:not_installed, :pre_commands}},
      state,
      sname,
      new_sname,
      release
    )
  end

  defp set_timeout_to_rollback(%{deployments: deployments} = state, sname, version, ports) do
    current_deployment = state.deployments[state.current]

    timer_ref =
      Process.send_after(
        self(),
        {:timeout_rollback, state.current, sname},
        state.deploy_rollback_timeout_ms,
        []
      )

    # The version put into service runs, even over a sname that a restart kept stopped. A window
    # that a restart reopens keeps fall_back?
    deployments =
      Map.put(
        deployments,
        state.current,
        Map.merge(current_deployment, %{
          timer_ref: timer_ref,
          sname: sname,
          version: version,
          ports: ports,
          state: :active,
          deploying?: true
        })
      )

    %{state | deployments: deployments}
  end

  # NOTE: Receiving a new deployment while the previous one is still in progress
  defp full_deployment(
         %{
           name: name,
           deployments: deployments,
           deployment_to_terminate: deployment_to_terminate
         } =
           state,
         new_sname,
         release
       )
       when deployment_to_terminate != nil do
    sname = state.deployments[state.current].sname
    ports = state.deployments[state.current].ports

    # A restart in the window leaves the instance empty, with the previous version to return to
    if sname do
      Logger.info(" # Terminating node: #{sname} before receiving running state")
      Monitor.stop_service(name, sname)
      Catalog.cleanup(sname)
    end

    # Return deployment to the current one
    deployments = Map.put(deployments, state.current, deployment_to_terminate)

    state = %{
      state
      | deployments: deployments,
        deployment_to_terminate: nil,
        available_ports: ports
    }

    full_deployment(state, new_sname, release)
  end

  defp full_deployment(
         %{
           current: instance,
           language: language,
           name: name,
           env: env,
           available_ports: available_ports
         } = state,
         new_sname,
         release
       ) do
    deployment_to_terminate = state.deployments[state.current]

    :global.trans({{__MODULE__, :deploy_lock}, self()}, fn ->
      Logger.info("Full deploy instance: #{instance} sname: #{new_sname}")

      Status.update(new_sname)

      Status.set_current_version_map(new_sname, release, deployment: :full_deployment)

      start_monitor_service!(%Monitor.Service{
        name: name,
        sname: new_sname,
        language: language,
        ports: available_ports,
        env: env,
        readiness: state.readiness,
        liveness: state.liveness,
        secrets: state.secrets,
        non_beam_distribution_env: state.non_beam_distribution_env
      })
    end)

    # A new window is a fallback only when check_deployment/1 marks it as one
    state
    |> set_timeout_to_rollback(new_sname, release.version, available_ports)
    |> put_in([Access.key!(:deployments), instance, Access.key(:fall_back?)], false)
    |> Map.put(:deployment_to_terminate, deployment_to_terminate)
    |> Map.put(:available_ports, [])
  end

  defp hot_upgrade(
         %{current: instance, name: name, language: language} = state,
         new_sname,
         release
       ) do
    # For hot code reloading, the previous deployment code is not changed
    sname = state.deployments[instance].sname

    result =
      :global.trans({{__MODULE__, :deploy_lock}, self()}, fn ->
        Logger.info("Hot upgrade instance: #{instance} sname: #{sname}")

        from_version = Status.current_version(sname)

        %{node: node} = Catalog.node_info(sname)

        upgrade_data = %Deployer.HotUpgrade.Execute{
          node: node,
          sname: sname,
          name: name,
          language: language,
          current_path: Catalog.current_path(sname),
          new_path: Catalog.new_path(sname),
          from_version: from_version,
          to_version: release.version,
          config_change: config_change?(release)
        }

        refresh_secrets(state, sname)

        case HotUpgrade.execute(upgrade_data) do
          :ok ->
            # The version it came from names the relup that was kept for this upgrade
            Status.set_current_version_map(sname, release,
              deployment: :hot_upgrade,
              from_version: from_version
            )

            # Cleanup Any folder left for the new sname
            Catalog.cleanup(new_sname)

            :ok

          error ->
            error
        end
      end)

    handle_hot_upgrade_result(result, state, sname, new_sname, release)
  end

  defp notify_application_ready(sname) do
    Foundation.Notifications.notify("application_ready", %{
      node: node(),
      sname: sname,
      version: to_string(Status.current_version(sname))
    })
  end

  # The ghost stays on this host, current.json still points other hosts to the version
  defp notify_version_ghosted(name, sname, version, reason) do
    Foundation.Notifications.notify("version_ghosted", %{
      node: node(),
      name: name,
      sname: sname,
      version: to_string(version),
      reason: reason
    })
  end

  defp ghost_version(name, sname, version_map) do
    {:ok, ghosted_version_list} = Status.add_ghosted_version(version_map)

    notify_version_ghosted(
      name,
      sname,
      version_map.version,
      "not running within deploy_rollback_timeout_ms"
    )

    ghosted_version_list
  end

  defp notify_fall_back_failed(sname, version) do
    Foundation.Notifications.notify("deployment_complete", %{
      node: node(),
      sname: sname,
      status: :error,
      message:
        "Rollback to #{version} did not run within deploy_rollback_timeout_ms, it is tried again",
      version: to_string(version)
    })
  end

  # The fallback leaves a version that this host ghosted, current.json still names it
  defp notify_deployment_rollback(name, sname, from_version, to_version) do
    Foundation.Notifications.notify("deployment_rollback", %{
      node: node(),
      name: name,
      sname: sname,
      from_version: to_string(from_version),
      to_version: to_string(to_version),
      reason: "#{from_version} is ghosted on this host"
    })
  end

  # The deployment wrote the version to the catalog before the sname reported running, so
  # the notification reads it from there instead of threading it through the call
  defp notify_deployment_complete(sname) do
    version = Status.current_version(sname)

    Foundation.Notifications.notify("deployment_complete", %{
      node: node(),
      sname: sname,
      status: :ok,
      message: "Full deployment applied successfully, version #{version}",
      version: to_string(version)
    })
  end

  # The release said it could hot upgrade, through its appup or jellyfish file, otherwise
  # this deployment would never have reached here. It then failed without the node having
  # been touched, so there is nothing to recover and no reason to restart it. Ghost the
  # version so the engine stops offering it and the application keeps serving what it runs
  defp handle_hot_upgrade_result(
         {:error, {:not_installed, reason}},
         %{name: name} = state,
         sname,
         new_sname,
         release
       ) do
    Logger.error(
      "Hot upgrade failed before the release was installed at sname: #{sname}, " <>
        "reason: #{inspect(reason)}. #{name} is still running " <>
        "#{Status.current_version(sname)}, ghosting version #{release.version}."
    )

    # Nothing was installed, so the folders prepared for the new sname are unused
    Catalog.cleanup(new_sname)

    {:ok, ghosted_version_list} =
      Status.add_ghosted_version(%Catalog.Version{
        version: release.version,
        hash: release.hash,
        pre_commands: release.pre_commands,
        hot_upgrade_config_change: Map.get(release, :hot_upgrade_config_change),
        # Nothing was installed, so the instance still runs the version the upgrade started from
        from_version: Status.current_version(sname),
        name: name,
        sname: sname,
        deployment: :hot_upgrade,
        inserted_at: NaiveDateTime.utc_now()
      })

    notify_version_ghosted(
      name,
      sname,
      release.version,
      "hot upgrade failed before install, reason: #{inspect(reason)}"
    )

    %{state | ghosted_version_list: ghosted_version_list}
  end

  defp handle_hot_upgrade_result(_result, state, sname, new_sname, release) do
    if Status.current_version(sname) != release.version do
      Logger.error("Hot Upgrade failed, running for full deployment")

      full_deployment(state, new_sname, release)
    else
      # The upgrade reported itself with the versions it moved between, so this report does not
      # complete a deployment, also in a window that a start up left open. It runs here, not as
      # a cast, so no schedule tick moves the rollout before it
      state
      |> put_in(
        [Access.key!(:deployments), state.current, Access.key(:version)],
        release.version
      )
      |> application_running(sname, complete?: false)
    end
  end

  def new_sname(name) do
    sname = Catalog.create_sname(name)

    # Setup Logs and folders
    Catalog.setup_new_node(sname)

    sname
  end
end
