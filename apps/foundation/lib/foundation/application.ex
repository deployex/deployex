defmodule Foundation.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  ### ==========================================================================
  ### Callback Functions
  ### ==========================================================================

  @impl true
  def start(_type, _args) do
    # Before anything else logs: the YAML can ask for the logs as JSON. Its
    # own log_format setting cannot change without a full restart, so a hot
    # upgrade has nothing new to apply here even though start/2 does not run
    # again for it.
    # credo:disable-for-next-line CredoHotUpgrades.Check.ApplicationStartSideEffects
    Foundation.LogFormat.apply()

    children =
      [
        {Phoenix.PubSub, name: Foundation.PubSub},
        {Finch, name: Foundation.Finch},
        Foundation.Notifications.Recent.Server,
        Foundation.Catalog.Local,
        Foundation.Peers,
        Foundation.Certificates.Manager.Supervisor,
        Foundation.Notifications.Supervisor
      ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Foundation.Supervisor]

    case Supervisor.start_link(children, opts) do
      {:ok, _pid} = response ->
        Foundation.Certificate.initialize_certificate_manager()
        Foundation.Notifications.initialize_notification_manager()
        response

      {:error, reason} = response ->
        Logger.error("Error Initializing Deployer Application reason: #{inspect(reason)}")
        response
    end
  end
end
