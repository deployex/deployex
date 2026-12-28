defmodule Deployer.Engine do
  @moduledoc false

  alias Deployer.Engine
  alias Foundation.Catalog
  alias Foundation.Language
  alias Foundation.Yaml.Application, as: YamlApplication
  alias Foundation.Yaml.Readiness

  ### ==========================================================================
  ### Public APIs
  ### ==========================================================================
  @doc """
  Initialize deployment worker based on the passed application
  """
  @spec init_worker(application :: map()) :: :ok
  def init_worker(%YamlApplication{} = application) do
    application |> Map.from_struct() |> init_worker()
  end

  def init_worker(%{} = application) do
    # The ghosted list is read by the worker itself, after it has subscribed
    service = struct(%Engine.Worker{}, default_readiness_without_otp(application))

    Engine.Supervisor.start_deployment(service)

    :ok
  end

  # A YamlApplication is always a map with :readiness already resolved by Foundation.Yaml,
  # including this same default - so this only ever changes anything for the %{} an
  # application config built straight in Elixir carries (config/dev.exs and the like, see
  # the "local-*" guides), which has no readiness key at all unless its author adds one.
  # Engine.Worker's own struct default (%Foundation.Yaml.Readiness{}, i.e. type: :otp) asks
  # the node of the application for its boot status - which a language with no node of its
  # own never has, so it would stay :starting forever, however it's actually doing
  defp default_readiness_without_otp(%{readiness: _} = application), do: application

  defp default_readiness_without_otp(%{language: language} = application) do
    if Language.supported?(language) and
         not Language.adapter_for(language).otp_distribution_supported?() do
      Map.put(application, :readiness, %Readiness{type: :timeout})
    else
      application
    end
  end

  defp default_readiness_without_otp(application), do: application

  @doc """
  Initialize all deployment supervisor based on the applications config
  """
  @spec init_all_workers() :: :ok
  def init_all_workers do
    Enum.each(Catalog.applications(), &init_worker/1)
    :ok
  end

  @doc """
  Notifies the deployment engine that the respective sname is running
  """
  @spec notify_application_running(sname :: String.t()) :: :ok
  def notify_application_running(sname), do: Engine.Worker.notify_application_running(sname)

  @doc """
  Force the deployment restart, which will redeploy nodes for the application.
  """
  @spec restart_deployments(name :: String.t()) :: :ok
  def restart_deployments(name), do: Engine.Worker.restart_deployments(name)
end
