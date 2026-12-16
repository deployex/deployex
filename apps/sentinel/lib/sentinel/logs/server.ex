defmodule Sentinel.Logs.Server do
  @moduledoc """
  GenServer that collects and store the logs received
  """
  use GenServer

  require Logger

  @behaviour Sentinel.Logs.Adapter

  alias Deployer.Monitor
  alias Foundation.Catalog
  alias Host.Terminal
  alias Sentinel.Logs.Message
  alias Sentinel.Logs.Output

  @logs_storage_table :logs_storage_table
  @logs_types "log-types"
  @registry_key "registry-snames"

  @available_log_types ["stdout", "stderr"]

  @one_minute_in_milliseconds 60_000
  @retention_data_delete_interval :timer.minutes(1)

  # :new_deploy fires as soon as a deployment starts, before the OS process exists, so the
  # log files maybe_init_log_table/1 waits for are not there yet. Retried a few times, a beat
  # apart, so a real instance that is merely slow to boot (contended CPU, many concurrent
  # deploys) is not mistaken for one that never produces logs at all - see
  # "Check no Terminal is created if there is no log file" in the test file, which relies on
  # a sname that stays without log files forever still being given up on.
  @new_deploy_retry_delay_ms 500
  @new_deploy_max_attempts 10

  @type t :: %__MODULE__{
          snames: [String.t()],
          expected_snames: [String.t()],
          sname_logs_tables: map(),
          sname_terminal_pids: map(),
          persist_data?: boolean(),
          data_retention_period: nil | non_neg_integer(),
          prune_timer_ref: nil | :timer.tref(),
          pending_new_deploy_snames: [String.t()]
        }

  defstruct snames: [],
            expected_snames: [],
            sname_logs_tables: %{},
            sname_terminal_pids: %{},
            persist_data?: false,
            data_retention_period: nil,
            prune_timer_ref: nil,
            pending_new_deploy_snames: []

  ### ==========================================================================
  ### Callback functions
  ### ==========================================================================
  @spec start_link(any()) :: :ignore | {:error, any()} | {:ok, pid()}
  def start_link(args) do
    name = Keyword.get(args, :name, __MODULE__)

    GenServer.start_link(__MODULE__, args, name: name)
  end

  @impl true
  def init(args) do
    # Create a general table to store information
    :ets.new(@logs_storage_table, [:set, :protected, :named_table])

    data_retention_period = Keyword.fetch!(args, :data_retention_period)

    {persist_data?, prune_timer_ref} =
      if data_retention_period do
        {:ok, ref} = :timer.send_interval(@retention_data_delete_interval, :prune_expired_entries)
        {true, ref}
      else
        {false, nil}
      end

    # Subscribe to receive notifications if any node is UP or Down
    :net_kernel.monitor_nodes(true)

    # Subscribe to receive a notification every time we have a new deploy
    Monitor.subscribe_new_deploy()

    # List all expected snames within the cluster
    expected_snames = Monitor.list() ++ [self_sname()]

    {sname_logs_tables, sname_terminal_pids} =
      Enum.reduce(expected_snames, {%{}, %{}}, fn sname, {tables, pids} ->
        case maybe_init_log_table(sname) do
          nil ->
            {tables, pids}

          {table, terminal_pids} ->
            {Map.put(tables, sname, table), Map.put(pids, sname, terminal_pids)}
        end
      end)

    {:ok,
     %{
       expected_snames: expected_snames,
       persist_data?: persist_data?,
       sname_logs_tables: sname_logs_tables,
       sname_terminal_pids: sname_terminal_pids,
       data_retention_period: data_retention_period,
       prune_timer_ref: prune_timer_ref,
       pending_new_deploy_snames: []
     }}
  end

  # Each entry is a log line or log type list written as it arrived, there is no source
  # to rebuild it from but itself. An upgrade that changes its shape also changes this
  # module, and starts writing and reading the new shape from then on
  @impl true
  def code_change(_old_vsn, state, _extra), do: {:ok, state}

  @impl true
  def handle_info(
        {:terminal_update,
         %{
           metadata: %{context: :terminal_logs, sname: reporter, type: log_key},
           source_pid: _pid,
           message: message
         }},
        %{
          expected_snames: expected_snames,
          persist_data?: persist_data?,
          sname_logs_tables: sname_logs_tables
        } =
          state
      ) do
    if reporter in expected_snames do
      sname_log_table = Map.get(sname_logs_tables, reporter)
      now = System.os_time(:millisecond)
      minute = unix_to_minutes(now)

      log_keys = get_types_by_sname(reporter)
      timed_log_type_key = log_type_key(log_key, minute)

      data = %Message{
        timestamp: now,
        log: message
      }

      if persist_data?, do: ets_append_to_list(sname_log_table, timed_log_type_key, data)

      notify_new_log_data(reporter, log_key, data)

      # After the dashboard, and without waiting: the output is written by another server
      Output.Server.forward(reporter, log_key, message)

      if log_key not in log_keys do
        :ets.insert(sname_log_table, {@logs_types, [log_key] ++ log_keys})
      end
    end

    {:noreply, state}
  end

  def handle_info({:new_deploy, source_node, sname}, state) do
    # A duplicate :new_deploy for an sname already being retried (e.g. a replayed PubSub
    # broadcast) must not start a second, independent retry chain racing the first one to
    # maybe_init_log_table/1 and Terminal.new/1
    if sname in state.pending_new_deploy_snames do
      {:noreply, state}
    else
      pending = [sname | state.pending_new_deploy_snames]

      handle_new_deploy(source_node, sname, @new_deploy_max_attempts, %{
        state
        | pending_new_deploy_snames: pending
      })
    end
  end

  def handle_info({:retry_new_deploy, source_node, sname, attempts_left}, state) do
    handle_new_deploy(source_node, sname, attempts_left, state)
  end

  def handle_info({:nodeup, _node}, state) do
    # Do Nothing, nodes are static assigned
    {:noreply, state}
  end

  def handle_info(
        {:nodedown, node},
        %{
          persist_data?: persist_data?,
          sname_logs_tables: sname_logs_tables,
          expected_snames: expected_snames
        } =
          state
      ) do
    # A node of another host is not one of this DeployEx, whatever its name: the DeployEx
    # of every host has the same one. The node of an sname is the one of this host
    with %{sname: sname} <- Catalog.node_info(node),
         true <- sname in expected_snames,
         %{node: ^node} <- Catalog.node_info(sname) do
      sname_log_table = Map.get(sname_logs_tables, sname)
      now = System.os_time(:millisecond)
      minute = unix_to_minutes(now)

      # Report Node Down at stderr
      log_type = "stderr"

      timed_log_type_key = log_type_key(log_type, minute)

      data = %Message{
        timestamp: now,
        log: "DeployEx detected node down for node: #{node}"
      }

      # An sname without a log file has no table
      if persist_data? and sname_log_table do
        ets_append_to_list(sname_log_table, timed_log_type_key, data)
      end

      notify_new_log_data(sname, log_type, data)
    end

    {:noreply, state}
  end

  def handle_info(
        :prune_expired_entries,
        %{sname_logs_tables: tables, data_retention_period: data_retention_period} = state
      ) do
    now_minutes = unix_to_minutes()
    retention_period = trunc(data_retention_period / @one_minute_in_milliseconds)
    deletion_period_to = now_minutes - retention_period - 1
    deletion_period_from = deletion_period_to - 2

    Enum.each(tables, fn {sname, table} ->
      sname
      |> get_types_by_sname()
      |> Enum.each(&prune_keys(&1, table, deletion_period_from, deletion_period_to))
    end)

    {:noreply, state}
  end

  @impl true
  def handle_cast({:update_data_retention_period, retention_period}, state) do
    # If decreasing retention period, immediately prune old data
    if retention_period && state.data_retention_period &&
         retention_period < state.data_retention_period do
      prune_old_data_immediately(state, retention_period)
    end

    # Start or cancel the periodic pruning timer based on the new retention period
    new_prune_timer_ref =
      cond do
        retention_period && is_nil(state.prune_timer_ref) ->
          {:ok, ref} =
            :timer.send_interval(@retention_data_delete_interval, :prune_expired_entries)

          ref

        is_nil(retention_period) && state.prune_timer_ref ->
          :timer.cancel(state.prune_timer_ref)
          nil

        true ->
          state.prune_timer_ref
      end

    {:noreply,
     %{state | data_retention_period: retention_period, prune_timer_ref: new_prune_timer_ref}}
  end

  @impl true
  def handle_call({:stop_tailing_for_app, name}, _from, state) do
    %{
      expected_snames: expected_snames,
      sname_logs_tables: sname_logs_tables,
      sname_terminal_pids: sname_terminal_pids
    } = state

    {snames_to_stop, remaining_snames} =
      Enum.split_with(expected_snames, &(Catalog.node_info(&1).name == name))

    Enum.each(snames_to_stop, fn sname ->
      sname_terminal_pids
      |> Map.get(sname, [])
      |> Enum.each(&Terminal.async_terminate/1)

      case Map.get(sname_logs_tables, sname) do
        nil -> :ok
        table -> if ets_table_exists?(table), do: :ets.delete(table)
      end

      ets_remove_from_list(@logs_storage_table, @registry_key, sname)
    end)

    {:reply, :ok,
     %{
       state
       | expected_snames: remaining_snames,
         sname_logs_tables: Map.drop(sname_logs_tables, snames_to_stop),
         sname_terminal_pids: Map.drop(sname_terminal_pids, snames_to_stop)
     }}
  end

  ### ==========================================================================
  ### ObserverWeb.Telemetry.Adapter implementation
  ### ==========================================================================
  @impl true
  def subscribe_for_new_logs(sname, key) do
    Phoenix.PubSub.subscribe(Sentinel.PubSub, logs_topic(sname, key))
  end

  @impl true
  def unsubscribe_for_new_logs(sname, key) do
    Phoenix.PubSub.unsubscribe(Sentinel.PubSub, logs_topic(sname, key))
  end

  @impl true
  def list_data_by_sname_log_type(sname, type, options \\ [])

  def list_data_by_sname_log_type(sname, type, options) do
    order = Keyword.get(options, :order, :asc)
    {first, last, keep?} = read_window(options)

    # An sname this server does not tail has no table, and has no lines
    case :ets.whereis(sname_log_table(sname)) do
      :undefined ->
        []

      sname_table ->
        # Newest minute first, and each minute keeps its newest message first, so a limit stops early
        last..first//-1
        |> Stream.flat_map(fn minute ->
          case :ets.lookup(sname_table, log_type_key(type, minute)) do
            [{_, value}] -> value
            _ -> []
          end
        end)
        |> Stream.filter(keep?)
        |> take(Keyword.get(options, :limit))
        |> then(&if order == :asc, do: Enum.reverse(&1), else: &1)
    end
  end

  # `between` is a time range in unix milliseconds, start included. `from` is the last minutes
  defp read_window(options) do
    case Keyword.get(options, :between) do
      {from_ms, to_ms} ->
        {unix_to_minutes(from_ms), unix_to_minutes(to_ms - 1),
         &(&1.timestamp >= from_ms and &1.timestamp < to_ms)}

      nil ->
        now_minutes = unix_to_minutes()
        {now_minutes - Keyword.get(options, :from, 15), now_minutes, fn _message -> true end}
    end
  end

  defp take(messages, nil), do: Enum.to_list(messages)
  defp take(messages, limit), do: Enum.take(messages, limit)

  @impl true
  def get_types_by_sname(nil), do: []

  def get_types_by_sname(sname) do
    sname
    |> sname_log_table()
    |> ets_lookup_if_exist(@logs_types, [])
  end

  @impl true
  def list_active_snames do
    ets_lookup_if_exist(@logs_storage_table, @registry_key, [])
  end

  @impl true
  def update_data_retention_period(retention_period) do
    msg = {:update_data_retention_period, retention_period}

    GenServer.cast(__MODULE__, msg)
  end

  @impl true
  def stop_tailing_for_app(name) do
    GenServer.call(__MODULE__, {:stop_tailing_for_app, name})
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp sname_log_table(sname), do: String.to_atom("deployex-logs::#{sname}")

  defp log_type_key(type, timestamp), do: "#{type}|#{timestamp}"

  defp unix_to_minutes(time \\ System.os_time(:millisecond)),
    do: trunc(time / @one_minute_in_milliseconds)

  defp ets_table_exists?(table_name) do
    case :ets.info(table_name) do
      :undefined -> false
      _info -> true
    end
  end

  defp ets_lookup_if_exist(table, key, default_return) do
    with true <- ets_table_exists?(table),
         [{_, value}] <- :ets.lookup(table, key) do
      value
    else
      _ ->
        default_return
    end
  end

  defp ets_append_to_list(table, key, new_item) do
    case :ets.lookup(table, key) do
      [{^key, current_list_data}] ->
        updated_list = [new_item | current_list_data]
        :ets.insert(table, {key, updated_list})
        updated_list

      [] ->
        # Key doesn't exist yet, create new list with just this item
        :ets.insert(table, {key, [new_item]})
        [new_item]
    end
  end

  defp ets_remove_from_list(table, key, item) do
    case :ets.lookup(table, key) do
      [{^key, current_list_data}] ->
        :ets.insert(table, {key, List.delete(current_list_data, item)})

      [] ->
        :ok
    end
  end

  # NOTE: PubSub topics
  defp logs_topic(sname, type), do: "deployex::logs::#{sname}::#{type}"

  defp notify_new_log_data(reporter, log_type, data) do
    Phoenix.PubSub.broadcast(
      Sentinel.PubSub,
      logs_topic(reporter, log_type),
      {:logs_new_data, reporter, log_type, data}
    )
  end

  defp handle_new_deploy(source_node, sname, attempts_left, state) do
    %{
      sname_logs_tables: sname_logs_tables,
      sname_terminal_pids: sname_terminal_pids,
      expected_snames: expected_snames
    } = state

    with true <- source_node == Node.self(),
         false <- sname in expected_snames,
         {table, terminal_pids} <- maybe_init_log_table(sname) do
      {:noreply,
       %{
         state
         | sname_logs_tables: Map.put(sname_logs_tables, sname, table),
           sname_terminal_pids: Map.put(sname_terminal_pids, sname, terminal_pids),
           expected_snames: expected_snames ++ [sname],
           pending_new_deploy_snames: List.delete(state.pending_new_deploy_snames, sname)
       }}
    else
      nil ->
        if attempts_left > 1 do
          Process.send_after(
            self(),
            {:retry_new_deploy, source_node, sname, attempts_left - 1},
            @new_deploy_retry_delay_ms
          )

          {:noreply, state}
        else
          Logger.warning(
            "Giving up on tailing logs for #{sname}: no log file appeared after " <>
              "#{@new_deploy_max_attempts} attempts (#{@new_deploy_max_attempts * @new_deploy_retry_delay_ms}ms)"
          )

          {:noreply,
           %{
             state
             | pending_new_deploy_snames: List.delete(state.pending_new_deploy_snames, sname)
           }}
        end

      _not_for_us_or_already_known ->
        {:noreply,
         %{
           state
           | pending_new_deploy_snames: List.delete(state.pending_new_deploy_snames, sname)
         }}
    end
  end

  defp maybe_init_log_table(sname) do
    create_terminal = fn log_type ->
      path = log_path(sname, log_type)
      commands = "tail -F -n 0 #{path}"
      # NOTE: tail always writes the file content to its own stdout, regardless
      #       of which log file is being followed, so the terminal must always
      #       capture :stdout. The log type is carried by the metadata.
      options = [:stdout]

      {:ok, pid} =
        Terminal.new(%Terminal{
          # node: node,
          commands: commands,
          options: options,
          target: self(),
          timeout_session: :infinity,
          metadata: %{context: :terminal_logs, sname: sname, type: log_type}
        })

      pid
    end

    log_files_exist? = fn sname ->
      @available_log_types
      |> Enum.all?(fn log_type ->
        sname
        |> log_path(log_type)
        |> File.exists?()
      end)
    end

    if log_files_exist?.(sname) do
      table = sname_log_table(sname)

      # Create Logs table
      :ets.new(table, [:set, :protected, :named_table])
      :ets.insert(table, {@logs_types, []})

      # Add sname the to registry
      ets_append_to_list(@logs_storage_table, @registry_key, sname)

      terminal_pids = Enum.map(@available_log_types, &create_terminal.(&1))

      {table, terminal_pids}
    else
      nil
    end
  end

  defp log_path(sname, "stdout") do
    Catalog.stdout_path(sname) || ""
  end

  defp log_path(sname, "stderr") do
    Catalog.stderr_path(sname) || ""
  end

  defp self_sname do
    [sname, _hostname] = Node.self() |> Atom.to_string() |> String.split(["@"])
    sname
  end

  defp prune_keys(key, table, deletion_period_from, deletion_period_to) do
    Enum.each(deletion_period_from..deletion_period_to, fn timestamp ->
      :ets.delete(table, log_type_key(key, timestamp))
    end)
  end

  defp prune_old_data_immediately(
         %{sname_logs_tables: tables, data_retention_period: old_retention},
         new_retention
       ) do
    now_minutes = unix_to_minutes()
    new_retention_minutes = trunc(new_retention / @one_minute_in_milliseconds)
    old_retention_minutes = trunc(old_retention / @one_minute_in_milliseconds)

    # Delete all data outside the new retention window
    deletion_from = now_minutes - old_retention_minutes - 2
    deletion_to = now_minutes - new_retention_minutes

    Enum.each(tables, fn {sname, table} ->
      sname
      |> get_types_by_sname()
      |> Enum.each(&prune_keys(&1, table, deletion_from, deletion_to))
    end)
  end
end
