defmodule DeployexWeb.ObanPostgresTest do
  @moduledoc """
  The Oban page against a real database, with an Oban instance that stands for the
  monitored application: it has queues and runs jobs, as the application does on its own
  node, and DeployEx reaches it through the database only.
  """
  use DeployexWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox

  alias DeployexWeb.Oban, as: Targets
  alias DeployexWeb.Oban.Repo
  alias Foundation.Yaml

  @moduletag :postgres
  @moduletag :capture_log

  @app_oban DeployexWeb.ObanPostgresTest.AppOban
  @app_repo :oban_postgres_test_app_repo

  defmodule AddOban do
    use Ecto.Migration

    def up, do: Oban.Migration.up()
    def down, do: Oban.Migration.down(version: 1)
  end

  defmodule Worker do
    use Oban.Worker, queue: :extra

    @impl true
    def perform(_job), do: :ok
  end

  setup [:set_mox_global]

  setup_all do
    url = System.fetch_env!("DEPLOYEX_TEST_DATABASE_URL")

    # The application: its own pool and an Oban instance with a queue
    Repo.put_options(@app_repo, url: url, pool_size: 3)

    start_supervised!(
      Supervisor.child_spec({Repo, [name: @app_repo, url: url, pool_size: 3]}, id: :app)
    )

    Repo.put_dynamic_repo(@app_repo)
    Ecto.Migrator.up(Repo, 20_260_101_000_000, AddOban, log: false)

    start_supervised!(
      {Oban,
       name: @app_oban,
       repo: Repo,
       get_dynamic_repo: fn -> @app_repo end,
       queues: [default: 1],
       plugins: false}
    )

    %{url: url}
  end

  setup %{url: url} do
    applications = Application.fetch_env!(:foundation, :applications)

    Application.put_env(:foundation, :applications, [
      application("myapp", url),
      application("other", url),
      application("empty", url, %Yaml.Oban{prefix: "no_such_schema"})
    ])

    on_exit(fn ->
      for target <- Targets.targets(), do: Targets.stop(target)
      Application.put_env(:foundation, :applications, applications)
    end)

    :ok
  end

  defp application(name, url, oban \\ %Yaml.Oban{}),
    do: %{name: name, env: ["DATABASE_URL=#{url}"], secrets: nil, oban: oban}

  defp eventually(fun, tries \\ 50) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && eventually(fun, tries - 1)
    end
  end

  test "opens the dashboard of an application whose database answers" do
    assert {:ok, %{instance: instance} = target} = Targets.open("myapp")
    assert :ok == Targets.check(target)
    refute Oban.Peer.leader?(instance)
    assert is_pid(Oban.whereis(instance))
  end

  test "says when the database has no Oban tables, and stops the dashboard" do
    assert {:error, ~s(The database has no Oban tables in the schema "no_such_schema".)} =
             Targets.open("empty")

    assert eventually(fn -> is_nil(Oban.whereis(Targets.instance("empty"))) end)
  end

  test "pausing and resuming a queue from DeployEx reaches the application" do
    {:ok, %{instance: instance}} = Targets.open("myapp")

    # The connection DeployEx listens and notifies with comes up in the background
    assert eventually(fn ->
             Oban.pause_queue(instance, queue: :default) == :ok and
               Oban.check_queue(@app_oban, queue: :default).paused
           end)

    assert eventually(fn ->
             Oban.resume_queue(instance, queue: :default) == :ok and
               not Oban.check_queue(@app_oban, queue: :default).paused
           end)
  end

  test "a queue the application starts everywhere does not stay in DeployEx, and its jobs run in the application" do
    {:ok, %{instance: instance, repo: repo}} = Targets.open("myapp")

    assert eventually(fn ->
             Oban.start_queue(@app_oban, queue: :extra, limit: 1) == :ok and
               is_pid(Oban.Registry.whereis(@app_oban, {:queue, "extra"}))
           end)

    assert eventually(fn -> is_nil(Oban.Registry.whereis(instance, {:queue, "extra"})) end)

    {:ok, job} = Oban.insert(@app_oban, Worker.new(%{}))

    assert eventually(fn ->
             {:ok, %{rows: [[state]]}} =
               Repo.query_on(
                 repo,
                 "SELECT state::text FROM oban_jobs WHERE id = $1",
                 [job.id],
                 []
               )

             state == "completed"
           end)

    Oban.stop_queue(@app_oban, queue: :extra)
  end

  describe "the page" do
    setup :log_in_default_user

    test "loads Oban Web for the application that is picked", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/oban?app=myapp")

      assert has_element?(view, ~s(#oban-frame[src="/oban-dash/myapp"]))
      refute has_element?(view, "#oban-error")

      # The application here has no oban_met, so nothing reports its queues
      send(view.pid, :reports)
      assert has_element?(view, "#oban-silent")
    end

    test "the dashboard of an application shows its instance", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/oban-dash/myapp")

      assert html =~ "DeployexWeb.Oban.Instance.Myapp"
      # Its links stay under the path of the application
      assert html =~ ~s(/oban-dash/myapp/queues)
    end

    test "the instance the browser remembers from another application is not used",
         %{conn: conn} do
      {:ok, _target} = Targets.open("other")

      {:ok, _view, html} =
        conn
        |> put_connect_params(%{
          "init_state" => %{"instance" => "DeployexWeb.Oban.Instance.Other"}
        })
        |> live("/oban-dash/myapp")

      assert html =~ "DeployexWeb.Oban.Instance.Myapp"
      refute html =~ "DeployexWeb.Oban.Instance.Other"
    end
  end
end
