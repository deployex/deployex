defmodule DeployexWeb.AgentApi.Apps do
  @moduledoc """
  Builds the agent API view of this host's monitored apps.

  Each value is plain data, so it encodes as JSON. The app env and the
  pre_commands are never included.
  """

  alias Deployer.HotUpgrade.Relup
  alias Deployer.Status
  alias Foundation.Catalog
  alias Foundation.Yaml.Readiness

  @type snapshot :: map()

  @doc """
  Lists a snapshot of every monitored app.
  """
  @spec list() :: {:ok, [snapshot()]} | {:error, :unavailable}
  def list do
    with {:ok, apps} <- monitored_apps() do
      {:ok, Enum.map(apps, &snapshot(&1, Status.ghosted_version_list(&1.name)))}
    end
  end

  @spec fetch(name :: String.t()) :: {:ok, snapshot()} | {:error, :not_found | :unavailable}
  def fetch(name) do
    with {:ok, app} <- find(name) do
      {:ok, snapshot(app, Status.ghosted_version_list(name))}
    end
  end

  @spec versions(name :: String.t()) :: {:ok, [map()]} | {:error, :not_found | :unavailable}
  def versions(name) do
    with {:ok, _app} <- find(name) do
      {:ok, name |> Status.history_version_list([]) |> Enum.map(&version/1)}
    end
  end

  @doc """
  The relup DeployEx kept for the hot upgrade of the app between two versions: what the
  upgrade does, and the script the node ran.
  """
  @spec relup(name :: String.t(), from_version :: String.t(), to_version :: String.t()) ::
          {:ok, map()} | {:error, :not_found | :unavailable}
  def relup(name, from_version, to_version) do
    with {:ok, _app} <- find(name), do: kept_relup(name, from_version, to_version)
  end

  @doc """
  The appup and jellyfish metadata DeployEx kept for every application the hot upgrade of the
  app between two versions replaced the code of.
  """
  @spec appup(name :: String.t(), from_version :: String.t(), to_version :: String.t()) ::
          {:ok, map()} | {:error, :not_found | :unavailable}
  def appup(name, from_version, to_version) do
    with {:ok, _app} <- find(name), do: kept_appup(name, from_version, to_version)
  end

  @deployex "deployex"

  @doc """
  The version history of DeployEx itself, which is the hot upgrades it applied to itself. A
  full installation of DeployEx is not recorded.
  """
  @spec deployex_versions() :: {:ok, [map()]}
  def deployex_versions,
    do: {:ok, @deployex |> Status.history_version_list([]) |> Enum.map(&version/1)}

  @doc """
  The relup DeployEx kept for a hot upgrade of itself between two versions.
  """
  @spec deployex_relup(from_version :: String.t(), to_version :: String.t()) ::
          {:ok, map()} | {:error, :not_found}
  def deployex_relup(from_version, to_version),
    do: kept_relup(@deployex, from_version, to_version)

  @doc """
  The appup and jellyfish metadata DeployEx kept for a hot upgrade of itself between two
  versions.
  """
  @spec deployex_appup(from_version :: String.t(), to_version :: String.t()) ::
          {:ok, map()} | {:error, :not_found}
  def deployex_appup(from_version, to_version),
    do: kept_appup(@deployex, from_version, to_version)

  defp kept_appup(name, from_version, to_version) do
    case Catalog.appup(name, from_version, to_version) do
      nil ->
        {:error, :not_found}

      appup ->
        {:ok,
         %{
           from_version: appup.from_version,
           to_version: appup.to_version,
           inserted_at: utc(appup.inserted_at),
           apps: appup.apps
         }}
    end
  end

  defp kept_relup(name, from_version, to_version) do
    case Catalog.relup(name, from_version, to_version) do
      nil ->
        {:error, :not_found}

      relup ->
        {:ok,
         %{
           from_version: relup.from_version,
           to_version: relup.to_version,
           inserted_at: utc(relup.inserted_at),
           summary: %{
             relup.summary
             | applications:
                 Enum.map(relup.summary.applications, fn {application, version} ->
                   %{name: application, version: version}
                 end)
           },
           # The steps the node ran, in order, each with what it means. A relup kept before
           # the steps were has none
           steps:
             Enum.map(Map.get(relup, :steps, []), fn step ->
               step |> Map.delete(:key) |> Map.put(:meaning, Relup.explain(step))
             end),
           # What the instruction that moves the version on traces and logs did on the node.
           # nil when the relup has no such instruction, or the node could not be asked
           version_update: Map.get(relup, :version_update),
           # The consolidated protocols it loaded
           protocols: Map.get(relup, :protocols),
           # What happened to the Broadway pipelines the upgrade stopped and started again
           pipelines: Map.get(relup, :pipelines),
           # What happened to the Oban queues it paused and to the jobs that were running
           jobs: Map.get(relup, :jobs),
           relup: relup.text
         }}
    end
  end

  @spec ghosted(name :: String.t()) :: {:ok, [map()]} | {:error, :not_found | :unavailable}
  def ghosted(name) do
    with {:ok, _app} <- find(name) do
      {:ok, name |> Status.ghosted_version_list() |> newest_first() |> Enum.map(&version/1)}
    end
  end

  @doc """
  The status server lists DeployEx from its first update on. Before it, the list is empty.
  """
  @spec ready?(monitoring :: [Status.t()]) :: boolean()
  def ready?(monitoring), do: Enum.any?(monitoring, &(&1.name == "deployex"))

  @doc """
  Returns the monitored apps in a `Deployer.Status` monitoring list, without DeployEx.
  """
  @spec monitored(monitoring :: [Status.t()]) :: [Status.t()]
  def monitored(monitoring), do: Enum.reject(monitoring, &(&1.name == "deployex"))

  @spec snapshot(app :: Status.t(), ghosted :: list()) :: snapshot()
  def snapshot(%Status{} = app, ghosted) do
    config = app.config || %{}

    %{
      name: app.name,
      language: app.language,
      replicas: app.replicas,
      mode: Map.get(config, :mode),
      manual_version: manual_version(config),
      ghosted_versions: ghosted |> newest_first() |> Enum.map(& &1.version),
      readiness: readiness(app.readiness),
      instances: Enum.map(app.children, &instance/1)
    }
  end

  # DeployEx itself has no readiness config; never reached today since only monitored apps
  # go through this snapshot, kept so a nil is never silently stringified instead
  defp readiness(nil), do: nil

  defp readiness(%Readiness{} = readiness) do
    %{
      type: readiness.type,
      checks_application_health: checks_application_health?(readiness)
    }
  end

  # Whether the probe can tell a release that boots from one that is actually serving -
  # the gap a release that boots but answers every request with an error falls through
  defp checks_application_health?(%Readiness{type: :http}), do: true
  defp checks_application_health?(%Readiness{type: :otp, function: function}), do: function != nil
  defp checks_application_health?(%Readiness{type: :timeout}), do: false

  @doc """
  Returns the monitored app with the given name. The name is checked against the monitored
  apps before any catalog read.
  """
  @spec find(name :: String.t()) :: {:ok, Status.t()} | {:error, :not_found | :unavailable}
  def find(name) do
    with {:ok, apps} <- monitored_apps() do
      case Enum.find(apps, &(&1.name == name)) do
        nil -> {:error, :not_found}
        app -> {:ok, app}
      end
    end
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  defp monitored_apps do
    with {:ok, monitoring} <- Status.monitoring(),
         true <- ready?(monitoring) do
      {:ok, monitored(monitoring)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp instance(%Status{} = instance) do
    %{
      sname: instance.sname,
      node: instance.node,
      version: instance.version,
      status: instance.status,
      otp: instance.otp,
      last_deployment: instance.last_deployment,
      crash_restart_count: instance.crash_restart_count,
      force_restart_count: instance.force_restart_count,
      started_at: instance.started_at,
      ports: Enum.map(instance.ports, &%{key: &1.key, port: &1.base})
    }
  end

  defp version(version) do
    %{
      version: version.version,
      hash: version.hash,
      sname: version.sname,
      deployment: version.deployment,
      # What the release asked for in current.json, null when it did not say
      hot_upgrade_config_change: Map.get(version, :hot_upgrade_config_change),
      # The version a hot upgrade started from, null for a full deployment. With `version`
      # it names the relup at /relups/:from_version/:to_version
      from_version: Map.get(version, :from_version),
      inserted_at: utc(version.inserted_at)
    }
  end

  # The catalog lists the ghosted versions in file order, a change broadcast lists the newest first
  defp newest_first(versions), do: Enum.sort_by(versions, &inserted_at/1, :desc)

  defp inserted_at(%{inserted_at: %NaiveDateTime{} = at}),
    do: NaiveDateTime.to_gregorian_seconds(at)

  # to_gregorian_seconds/1 returns {seconds, microseconds}, so {0, 0} is below every real time and :desc lists it last
  defp inserted_at(_version), do: {0, 0}

  # The catalog writes inserted_at with NaiveDateTime.utc_now/0
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp utc(_at), do: nil

  # The automatic mode keeps the last pinned version in the config, so read it only when manual
  defp manual_version(%{mode: :manual, manual_version: %{version: version}}), do: version
  defp manual_version(_config), do: nil
end
