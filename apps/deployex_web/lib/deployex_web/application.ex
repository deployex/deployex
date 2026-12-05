defmodule DeployexWeb.Application do
  @moduledoc false

  use Application

  require Logger

  alias DeployexWeb.AgentApi.Tokens
  alias DeployexWeb.OAuth.Config
  alias DeployexWeb.Oban.Audit

  ### ==========================================================================
  ### Callback Functions
  ### ==========================================================================
  @impl true
  def start(_type, _args) do
    # These three warn about, or react to, the OAuth/token env and YAML config,
    # which cannot change without a full restart, and Audit.attach/0 reattaches
    # through a __MODULE__-qualified capture that already dispatches to
    # whatever code is current. A hot upgrade has nothing stale to refresh here
    # even though start/2 does not run again for it.
    # credo:disable-for-next-line CredoHotUpgrades.Check.ApplicationStartSideEffects
    Config.warn_if_incomplete()
    # credo:disable-for-next-line CredoHotUpgrades.Check.ApplicationStartSideEffects
    Tokens.warn_if_misconfigured()
    # credo:disable-for-next-line CredoHotUpgrades.Check.ApplicationStartSideEffects
    Audit.attach()

    children = [
      DeployexWeb.Cache,
      DeployexWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:deployex_web, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: DeployexWeb.PubSub},
      # Shell sessions outlive the page that opened them
      {Registry, keys: :unique, name: DeployexWeb.Shell.Registry},
      {DynamicSupervisor, name: DeployexWeb.Shell.Supervisor, strategy: :one_for_one},
      # Start the Finch HTTP client for sending emails
      {Finch, name: DeployexWeb.Finch},
      # The Oban dashboards of the monitored applications, each started when its page is opened
      {DynamicSupervisor, name: DeployexWeb.Oban.Supervisor, strategy: :one_for_one},
      # Start a worker by calling: DeployexWeb.Worker.start_link(arg)
      # {DeployexWeb.Worker, arg},
      # Start to serve requests, typically the last entry
      DeployexWeb.Endpoint,
      DeployexWeb.AgentApi.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: DeployexWeb.Supervisor]

    case Supervisor.start_link(children, opts) do
      {:ok, _pid} = response ->
        notify_finish_deployment()
        response

      {:error, reason} = response ->
        Logger.error("Error Initializing DeployexWeb Application reason: #{inspect(reason)}")
        response
    end
  end

  ### ==========================================================================
  ### Private Functions
  ### ==========================================================================
  defp notify_finish_deployment do
    Foundation.Notifications.notify("deployment_complete", %{
      node: node(),
      sname: "deployex",
      status: :ok,
      message: "deployment completed with success"
    })
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    DeployexWeb.Endpoint.config_change(changed, removed)
    DeployexWeb.AgentApi.Endpoint.config_change(changed, removed)
    :ok
  end
end
