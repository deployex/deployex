defmodule DeployexWeb.ObanLive do
  @moduledoc """
  The Oban jobs of a monitored application, with Oban Web in a frame.

  The page lists the applications that have an `oban` section in the YAML. Picking one
  starts its dashboard when it is not running, checks that its database answers, and
  loads Oban Web for it. See `DeployexWeb.Oban`.
  """
  use DeployexWeb, :live_view

  alias DeployexWeb.Oban, as: Targets
  alias DeployexWeb.Oban.Dashboard

  # How long the nodes of the application are given to report their queues
  @reports_after 10_000

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_path={@current_path}
      current_user={@current_user}
      host_info={@host_info}
      recent_events={@recent_events}
      socket={@socket}
    >
      <div class="mx-auto flex max-w-[1240px] flex-col gap-4 px-7 pt-6 pb-12 max-md:px-4">
        <header>
          <h1 class="text-[1.625rem] font-bold tracking-[-0.02em]">Oban</h1>
          <p class="dx-muted mt-1 text-[0.8125rem]">
            {if @selected,
              do: "The jobs of #{@selected.name}, read from its database",
              else: "The background jobs of an application, read from its database"}
          </p>
        </header>

        <section :if={@targets == []} id="oban-none" class="dx-card flex flex-col gap-2 p-5">
          <p class="text-[0.875rem]">
            No application has an <code class="dx-mono">oban</code> section in the YAML.
          </p>
          <p class="dx-muted text-[0.8125rem]">
            Add one to an application that uses Oban and DeployEx shows its jobs here. It needs
            the address of the database, which it reads from the environment variable the
            application reads it from, <code class="dx-mono">DATABASE_URL</code>
            unless <code class="dx-mono">database_url_env</code>
            names another.
          </p>
        </section>

        <section
          :if={@targets != [] and is_nil(@selected)}
          id="oban-targets"
          class="dx-card flex flex-col gap-2 p-5"
        >
          <.link
            :for={target <- @targets}
            id={"oban-target-#{target.name}"}
            patch={~p"/oban?#{%{app: target.name}}"}
            class="dx-btn flex items-center justify-between gap-3 text-left"
          >
            <span class="font-semibold">{target.name}</span>
            <span class="dx-muted text-[0.8125rem]">Open →</span>
          </.link>
        </section>

        <section :if={@selected} class="dx-card overflow-hidden">
          <div class="flex flex-wrap items-center justify-between gap-3 border-b border-(--dx-border) px-4 py-2">
            <span class="text-[0.8125rem]">
              <b>{@selected.name}</b>
              <span :if={@silent?} id="oban-silent" class="dx-muted">
                · No node reports its queues. The queues page and the counters need
                <code class="dx-mono">oban_met</code>
                in the application, which comes with <code class="dx-mono">oban_web</code>.
              </span>
            </span>
            <.link :if={length(@targets) > 1} patch={~p"/oban"} class="dx-btn">
              Change application
            </.link>
          </div>
          <div :if={@status == :starting} class="dx-muted px-5 py-6 text-[0.875rem]">
            Connecting to the database of {@selected.name}…
          </div>
          <div
            :if={match?({:error, _}, @status)}
            id="oban-error"
            class="flex flex-col items-start gap-3 px-5 py-6"
          >
            <p class="text-[0.875rem]">{elem(@status, 1)}</p>
            <.link navigate={~p"/oban?#{%{app: @selected.name}}"} class="dx-btn">Try again</.link>
          </div>
          <iframe
            :if={@status == :ok}
            id="oban-frame"
            src={Dashboard.path(@selected.name)}
            class="block h-[calc(100dvh-var(--dx-topbar-height)-6.5rem)] w-full border-0"
            title={"Oban Web, #{@selected.name}"}
          ></iframe>
        </section>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:current_path, "/oban")
     |> assign(:page_title, "Oban")
     |> assign(:reports_timer, nil)}
  end

  @impl true
  def handle_params(params, _url, socket) do
    targets = Targets.targets()

    # With one application there is nothing to pick
    name = params["app"] || (match?([_one], targets) && hd(targets).name)
    selected = Enum.find(targets, &(&1.name == name))

    {:noreply,
     socket
     |> assign(targets: targets, selected: selected, silent?: false)
     |> connect()}
  end

  @impl true
  def handle_info(:reports, %{assigns: %{selected: %{} = selected, status: :ok}} = socket),
    do: {:noreply, assign(socket, :silent?, Targets.silent?(selected))}

  def handle_info(_message, socket), do: {:noreply, socket}

  # The first render, before the socket connects, starts nothing
  defp connect(%{assigns: %{selected: nil}} = socket), do: assign(socket, :status, nil)

  defp connect(%{assigns: %{selected: selected}} = socket) do
    if connected?(socket) do
      status =
        case Targets.open(selected.name) do
          {:ok, _target} -> :ok
          {:error, _reason} = error -> error
        end

      socket |> assign(:status, status) |> schedule_reports()
    else
      assign(socket, :status, :starting)
    end
  end

  defp schedule_reports(socket) do
    if socket.assigns.reports_timer, do: Process.cancel_timer(socket.assigns.reports_timer)

    assign(socket, :reports_timer, Process.send_after(self(), :reports, @reports_after))
  end
end
