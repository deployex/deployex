defmodule DeployexWeb.Oban.Audit do
  @moduledoc """
  Logs what a user does to the jobs and the queues of an application from Oban Web: who,
  what, and on which application. Looking at a page is not logged.
  """
  require Logger

  @event [:oban_web, :action, :stop]

  @spec attach() :: :ok
  def attach do
    _ = :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach(__MODULE__, @event, &__MODULE__.handle_event/4, nil)
  end

  @doc false
  def handle_event(@event, _measurements, %{action: :mount}, _config), do: :ok

  def handle_event(@event, _measurements, %{action: action} = metadata, _config) do
    user = Map.get(metadata, :user) || %{}

    Logger.info(
      "Oban Web: #{Map.get(user, :name) || "unknown"} did #{action} " <>
        "on #{Map.get(user, :app) || "unknown"}"
    )
  end

  def handle_event(_event, _measurements, _metadata, _config), do: :ok
end
