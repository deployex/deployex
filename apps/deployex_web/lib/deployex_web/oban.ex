defmodule DeployexWeb.Oban do
  @moduledoc """
  The Oban jobs of the monitored applications, shown with Oban Web.

  DeployEx does not ask the node of the application for them. The jobs are rows in the
  database of the application, and what Oban Web does to a queue or to a running job
  travels through that same database, so a connection to it is all this needs. An
  application takes part when it has an `oban` section in the YAML, see
  `Foundation.Yaml.Oban`.

  Each application gets a target: a connection pool, a dashboard-only Oban instance and
  a guard, see `DeployexWeb.Oban.Target`. A target starts the first time its page is
  opened, so an application nobody looks at costs no connection, and a database that
  cannot be reached never keeps DeployEx from starting.
  """

  alias DeployexWeb.Oban.Repo
  alias DeployexWeb.Oban.Target

  @supervisor DeployexWeb.Oban.Supervisor
  # How long a database is given to answer the first query, the pool connects in the background
  @check_timeout 5_000
  @check_every 100

  @type target :: %{name: String.t(), instance: module(), repo: atom(), config: struct()}

  @doc """
  The applications that have an `oban` section, in the order of the YAML.
  """
  @spec targets() :: [target()]
  def targets do
    for %{name: name} = application <- Foundation.Catalog.applications(),
        config = Map.get(application, :oban),
        not is_nil(config) do
      %{name: to_string(name), instance: instance(name), repo: repo(name), config: config}
    end
  end

  @doc """
  The target of an application, `nil` when it has no `oban` section.

  The name comes from a URL, so it is looked up among the configured ones and never made
  into an atom itself.
  """
  @spec target(String.t() | nil) :: target() | nil
  def target(name), do: Enum.find(targets(), &(&1.name == name))

  @doc """
  The name of the Oban instance of an application.

  Oban Web prints it and reads it back as a module, so it has to look like one.

  ## Examples

      iex> DeployexWeb.Oban.instance("myphoenixapp")
      DeployexWeb.Oban.Instance.Myphoenixapp
      iex> DeployexWeb.Oban.instance("my-app_2")
      DeployexWeb.Oban.Instance.MyApp2
      iex> DeployexWeb.Oban.instance("2fast")
      DeployexWeb.Oban.Instance.App2fast
  """
  @spec instance(String.t() | atom()) :: module()
  def instance(name) do
    camelized =
      name
      |> to_string()
      |> String.replace(~r/[^a-zA-Z0-9]+/, "_")
      |> Macro.camelize()

    camelized = if camelized =~ ~r/\A[A-Z]/, do: camelized, else: "App" <> camelized

    Module.concat(DeployexWeb.Oban.Instance, camelized)
  end

  @doc """
  The name the connection pool of an application is registered with.
  """
  @spec repo(String.t() | atom()) :: atom()
  def repo(name), do: :"deployex_web_oban_repo_#{name}"

  @doc """
  Starts the target of an application when it is not running, and starts it again when
  what it connects with has changed since.
  """
  @spec ensure_started(String.t() | nil) :: {:ok, target()} | {:error, String.t()}
  def ensure_started(name) do
    with %{} = target <- target(name) || {:error, "#{name} has no oban section in the YAML"},
         {:ok, options} <- repo_options(target) do
      case {Oban.whereis(target.instance), Repo.options(target.repo)} do
        {pid, ^options} when is_pid(pid) ->
          {:ok, target}

        _stopped_or_changed ->
          stop(target)
          start(target, options)
      end
    end
  end

  @doc """
  Starts the target of an application and checks its database.

  A target whose database does not answer, or has no Oban tables, is stopped again: left
  running it would try to connect twice a second, and log each try, for as long as nobody
  looks. Opening the page again starts it again. It is stopped in the background, since
  Oban takes a few seconds to stop when it has no connection, and the page does not wait
  for that.
  """
  @spec open(String.t() | nil) :: {:ok, target()} | {:error, String.t()}
  def open(name) do
    with {:ok, target} <- ensure_started(name) do
      case check(target) do
        :ok ->
          {:ok, target}

        {:error, _reason} = error ->
          {:ok, _pid} = Task.start(fn -> stop(target) end)
          error
      end
    end
  end

  @doc """
  Stops the target of an application, and closes its connections.
  """
  @spec stop(target()) :: :ok
  def stop(target) do
    case Process.whereis(Target.name(target)) do
      nil ->
        :ok

      pid ->
        stop_metrics(target.instance)
        _ = DynamicSupervisor.terminate_child(@supervisor, pid)
        # Oban watches the instance to remove its metrics, and finds them gone. That has to
        # be over before the instance starts again, or it would remove the new ones
        Process.sleep(50)
    end
  end

  # Oban keeps the metrics of an instance in a supervisor of its own, and removes them once
  # the instance is down. Until then they ask an instance that is stopping who the leader
  # is, and crash. So they go first
  defp stop_metrics(instance) do
    id = Oban.Registry.via(instance, Oban.Met)

    with :ok <- Supervisor.terminate_child(Oban.Met.Supervisor, id) do
      Supervisor.delete_child(Oban.Met.Supervisor, id)
    end

    :ok
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Whether the database of a started target answers and has the tables of Oban.
  """
  @spec check(target()) :: :ok | {:error, String.t()}
  def check(%{repo: repo, config: %{prefix: prefix}}) do
    check(repo, prefix, System.monotonic_time(:millisecond) + check_timeout())
  end

  @tables_query "SELECT 1 FROM information_schema.tables " <>
                  "WHERE table_schema = $1 AND table_name = 'oban_jobs'"

  # A query that finds no connection fails at once instead of waiting in the queue of the
  # pool, and is tried again until the deadline: the answer comes as soon as the pool has
  # connected, and a database that is away is reported after a known time
  defp check(repo, prefix, deadline) do
    case Repo.query_on(repo, @tables_query, [prefix], timeout: @check_timeout, queue: false) do
      {:ok, %{num_rows: 0}} ->
        {:error, ~s(The database has no Oban tables in the schema "#{prefix}".)}

      {:ok, _result} ->
        :ok

      {:error, error} ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(@check_every)
          check(repo, prefix, deadline)
        else
          reason = error |> Exception.message() |> String.split("\n") |> hd()
          {:error, "The database does not answer: #{reason}"}
        end
    end
  end

  defp check_timeout,
    do: Application.get_env(:deployex_web, __MODULE__, [])[:check_timeout] || @check_timeout

  @doc """
  Whether no node of the application reports its queues.

  The reports come from `oban_met`, which Oban Web brings to the application that mounts
  it. An application that only has `oban` runs its jobs and reports nothing, and the
  queues page and the counters stay empty.
  """
  @spec silent?(target()) :: boolean()
  def silent?(%{instance: instance}) do
    Oban.Met.checks(instance) == []
  catch
    _kind, _reason -> true
  end

  @doc """
  The options of the connection pool of a target, from the `oban` section and the
  environment variable it names.
  """
  @spec repo_options(target()) :: {:ok, Keyword.t()} | {:error, String.t()}
  def repo_options(%{name: name, config: config}) do
    with {:ok, url} <- database_url(name, config) do
      {:ok,
       [
         url: url,
         pool_size: config.pool_size,
         ssl: ssl_options(config, url)
       ]}
    end
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  defp start(target, options) do
    Repo.put_options(target.repo, options)

    case DynamicSupervisor.start_child(@supervisor, {Target, target}) do
      {:ok, _pid} ->
        {:ok, target}

      {:error, {:already_started, _pid}} ->
        {:ok, target}

      {:error, reason} ->
        {:error, "Could not start the Oban dashboard of #{target.name}: #{inspect(reason)}"}
    end
  end

  # Where the application itself gets it from: its secrets, then its env, then the
  # environment DeployEx runs with, which the application inherits
  defp database_url(name, %{database_url_env: key}) do
    application = Enum.find(Foundation.Catalog.applications(), &(to_string(&1.name) == name))

    with nil <- from_secrets(Map.get(application, :secrets), key),
         nil <- from_env(Map.get(application, :env) || [], key),
         nil <- System.get_env(key) do
      {:error, "#{key} is not in the secrets of #{name}, in its env, or in the environment"}
    else
      url -> {:ok, url}
    end
  end

  defp from_secrets(nil, _key), do: nil

  defp from_secrets(%{adapter: adapter, path: path}, key) do
    case adapter.application_env(path) do
      {:ok, env} -> Enum.find_value(env, fn {env_key, value} -> env_key == key && value end)
      {:error, _reason} -> nil
    end
  end

  defp from_env(env, key) do
    Enum.find_value(env, fn entry ->
      case String.split(entry, "=", parts: 2) do
        [^key, value] -> value
        _other -> nil
      end
    end)
  end

  defp ssl_options(%{ssl: false}, _url), do: false
  defp ssl_options(%{ssl: true, cacertfile: nil}, _url), do: true

  defp ssl_options(%{ssl: true, cacertfile: cacertfile}, url) do
    [
      verify: :verify_peer,
      cacertfile: cacertfile,
      depth: 10,
      server_name_indication: String.to_charlist(URI.parse(url).host || "")
    ]
  end
end
