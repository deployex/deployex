defmodule Deployer.Monitor do
  @moduledoc """
  This module will provide module abstraction
  """

  alias Deployer.Monitor
  alias Foundation.Catalog
  alias Foundation.Yaml.Liveness
  alias Foundation.Yaml.Readiness

  @behaviour Monitor.Adapter

  @typedoc """
  A restart of the instance: a crash, or one an operator, the watchdog or a failing liveness
  probe asked for, with the watchdog's metric or the probe's failure count as its detail.
  """
  @type restart :: %{
          at: DateTime.t(),
          cause: :crash | :operator | :watchdog | :liveness,
          detail: String.t() | nil
        }

  @type t :: %__MODULE__{
          current_pid: pid() | nil,
          os_pid: non_neg_integer() | nil,
          name: String.t() | nil,
          sname: String.t() | nil,
          port: non_neg_integer(),
          ports: list(),
          env: list(),
          language: String.t() | nil,
          status: :idle | :running | :starting | :pre_commands,
          crash_restart_count: integer(),
          consecutive_crash_count: integer(),
          force_restart_count: integer(),
          watchdog_restart_count: integer(),
          liveness_restart_count: integer(),
          restarts: [restart()],
          start_time: nil | integer(),
          started_at: nil | DateTime.t(),
          last_crash_at: nil | DateTime.t(),
          readiness: Readiness.t(),
          liveness: Liveness.t() | nil,
          secrets: Foundation.Yaml.Secrets.t() | nil,
          retry_delay_pre_commands: integer(),
          pre_commands_run: map() | nil,
          reported_pre_commands: [String.t()],
          non_beam_distribution_env: boolean()
        }

  defstruct current_pid: nil,
            os_pid: nil,
            name: nil,
            sname: nil,
            port: 0,
            ports: [],
            env: nil,
            language: nil,
            status: :idle,
            crash_restart_count: 0,
            consecutive_crash_count: 0,
            force_restart_count: 0,
            watchdog_restart_count: 0,
            liveness_restart_count: 0,
            restarts: [],
            start_time: nil,
            started_at: nil,
            last_crash_at: nil,
            readiness: %Readiness{},
            liveness: nil,
            secrets: nil,
            retry_delay_pre_commands: nil,
            pre_commands_run: nil,
            reported_pre_commands: [],
            non_beam_distribution_env: false

  ### ==========================================================================
  ### Callback function implementation
  ### ==========================================================================

  @doc """
  Starts monitor service for an specific service
  """
  @impl true
  @spec start_service(service :: Monitor.Service.t()) ::
          {:ok, pid()} | {:error, {:already_started, pid()} | any()}
  def start_service(%Monitor.Service{} = service) do
    default().start_service(service)
  end

  @doc """
  Stops a monitor service for an specific name/sname
  """
  @impl true
  @spec stop_service(name :: String.t() | nil, sname :: String.t() | nil) :: :ok
  def stop_service(name, sname), do: default().stop_service(name, sname)

  @doc """
  This function forces a restart of the application. The options name its `cause`, `:operator` (the default)
  or `:watchdog`, and a `detail`, like the watchdog's metric.
  """
  @impl true
  @spec restart(sname :: String.t(), options :: keyword()) ::
          :ok | {:error, :application_is_not_running}
  def restart(sname, options \\ []), do: default().restart(sname, options)

  @doc """
  Starts an instance that waits on a language with no adapter, once the YAML names a
  language that has one, and with that language. Nothing else tries such an instance
  again (see `Deployer.Monitor.Application.run_service/2`), so this is how the change of
  the YAML reaches it without a new deploy. It does nothing for any other instance: one
  that runs, and one that waits for its release or its secrets, which is tried again on a
  timer of its own.
  """
  @impl true
  @spec retry_run_service(sname :: String.t()) :: :ok
  def retry_run_service(sname), do: default().retry_run_service(sname)

  @doc """
  Retrieve the expected current version for the application
  """
  @impl true
  @spec state(sname :: String.t()) :: Deployer.Monitor.t()
  def state(sname), do: default().state(sname)

  @doc """
  Run the pre_commands for a hot upgrade and wait for the result, as the previous DeployEx version
  did. Only an engine worker of that version calls it, during a DeployEx hot upgrade. It installs
  whatever the reply says, so a failure stops the app's monitor and the monitored app.
  """
  @impl true
  @spec run_pre_commands(
          sname :: String.t(),
          pre_commands :: list(),
          app_bin_path :: Monitor.Adapter.bin_path()
        ) ::
          {:ok, list()} | {:error, :pre_commands | :rescued}
  def run_pre_commands(sname, pre_commands, app_bin_path),
    do: default().run_pre_commands(sname, pre_commands, app_bin_path)

  @doc """
  Ask the monitor to run the pre_commands for a hot upgrade. `ref` monitors the monitor process
  and belongs to the caller, which demonitors it after the result. The caller gets
  `{:pre_commands_started, ref}` when the run starts, then
  `{:pre_commands_result, ref, {:ok, cmds} | {:error, :pre_commands | :busy | :app_down}}`, or a
  `:DOWN` for `ref` if the monitor exits. `:busy` means nothing ran, `:app_down` means the
  pre_commands ran and the monitored app is not running.
  """
  @impl true
  @spec start_pre_commands(
          sname :: String.t(),
          pre_commands :: list(),
          app_bin_path :: Monitor.Adapter.bin_path()
        ) ::
          {:ok, reference()} | {:error, :not_running}
  def start_pre_commands(sname, pre_commands, app_bin_path),
    do: default().start_pre_commands(sname, pre_commands, app_bin_path)

  @doc """
  Read the secrets of the application again and put them in the environment of its running
  node, for a hot upgrade.

  A hot upgrade keeps the OS process of the application, and with it the environment it was
  started with. The runtime configuration of the new version is resolved on that node, so a
  secret the new version needs, or one that changed, has to be in its environment first.
  A secret that is no longer in the secret store is removed.

  It returns an error when the secrets cannot be read or the node cannot be updated. The
  reason never holds a value.
  """
  @impl true
  @spec refresh_secrets(sname :: String.t()) :: :ok | {:error, any()}
  def refresh_secrets(sname), do: default().refresh_secrets(sname)

  @doc """
  Stop the pre_commands run that `ref` asked for. No result is sent for it.
  """
  @impl true
  @spec cancel_pre_commands(sname :: String.t(), ref :: reference()) :: :ok
  def cancel_pre_commands(sname, ref), do: default().cancel_pre_commands(sname, ref)

  @doc """
  Return a list of all snames that are being handled
  """
  @impl true
  @spec list() :: list()
  def list, do: default().list()

  @doc """
  Whether the instance runs: running, or running a hot upgrade's pre_commands. Start up pre_commands have
  no pid yet.
  """
  @spec serving?(map()) :: boolean()
  def serving?(%{status: :running}), do: true
  def serving?(%{status: :pre_commands, current_pid: pid}) when is_pid(pid), do: true
  def serving?(_state), do: false

  @impl true
  @spec list(options :: Keyword.t()) :: list()
  def list(options), do: default().list(options)

  @doc """
  Subscribe to Monitor New deploy Event
  """
  @impl true
  @spec subscribe_new_deploy() :: :ok
  def subscribe_new_deploy, do: default().subscribe_new_deploy()

  @doc """
  Initialize one monitor supervisor per monitored application
  """
  @spec init_monitor_supervisor(name :: String.t()) :: :ok
  def init_monitor_supervisor(name) do
    _ = Monitor.Supervisor.create_monitor_supervisor(name)

    :ok
  end

  @doc """
  Initialize all monitor supervisor based on the applications config
  """
  @spec init_all_monitor_supervisors :: :ok
  def init_all_monitor_supervisors do
    Enum.each(Catalog.applications(), fn %{name: name} ->
      init_monitor_supervisor(name)
    end)

    :ok
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp default, do: Application.fetch_env!(:deployer, __MODULE__)[:adapter]
end
