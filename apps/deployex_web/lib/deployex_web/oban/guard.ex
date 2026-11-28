defmodule DeployexWeb.Oban.Guard do
  @moduledoc """
  Stops a queue that was started in the dashboard-only Oban instance of an application.

  `Oban.start_queue/2` starts the queue on every node that listens, unless it is told to
  stay local, and DeployEx listens. See `DeployexWeb.Oban.Engine` for why such a queue is
  harmless meanwhile.
  """
  use GenServer

  require Logger

  @sweep_after 500

  @spec start_link(module()) :: GenServer.on_start()
  def start_link(instance), do: GenServer.start_link(__MODULE__, instance)

  @impl true
  def init(instance) do
    :ok = Oban.Notifier.listen(instance, :signal)
    {:ok, instance}
  end

  @impl true
  def handle_info({:notification, :signal, %{"action" => "start"}}, instance) do
    Process.send_after(self(), :sweep, @sweep_after)
    {:noreply, instance}
  end

  def handle_info(:sweep, instance) do
    for %{queue: queue} <- Oban.check_all_queues(instance) do
      Logger.warning(
        "Stopping the queue #{queue} that was started in #{inspect(instance)}, " <>
          "DeployEx shows the jobs of an application and does not run them"
      )

      Oban.stop_queue(instance, queue: queue, local_only: true)
    end

    {:noreply, instance}
  catch
    _kind, _reason -> {:noreply, instance}
  end

  def handle_info(_message, instance), do: {:noreply, instance}
end
