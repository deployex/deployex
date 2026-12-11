defmodule DeployexWeb.ObanTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias DeployexWeb.Oban, as: Targets
  alias DeployexWeb.Oban.Engine
  alias DeployexWeb.Oban.Resolver
  alias DeployexWeb.Oban.Target
  alias Foundation.Yaml
  alias Oban.Engines.Basic

  doctest DeployexWeb.Oban

  # Nothing listens on port 1, so the pool starts and never connects
  @unreachable "ecto://postgres:postgres@127.0.0.1:1/myapp"

  setup do
    applications = Application.fetch_env!(:foundation, :applications)
    on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)
    :ok
  end

  defp put_applications(applications),
    do: Application.put_env(:foundation, :applications, applications)

  defp application(name, attrs \\ %{}) do
    Map.merge(%{name: name, env: [], secrets: nil, oban: %Yaml.Oban{}}, Map.new(attrs))
  end

  describe "targets/0" do
    test "only the applications with an oban section are targets" do
      put_applications([application("with"), application("without", oban: nil), %{name: "old"}])

      assert [%{name: "with", instance: DeployexWeb.Oban.Instance.With}] = Targets.targets()
      assert %{name: "with"} = Targets.target("with")
      assert nil == Targets.target("without")
      assert nil == Targets.target("old")
      assert nil == Targets.target(nil)
    end
  end

  describe "repo_options/1" do
    test "reads the address from the env of the application" do
      put_applications([application("myapp", env: ["OTHER=1", "DATABASE_URL=#{@unreachable}"])])

      assert {:ok, options} = Targets.repo_options(Targets.target("myapp"))
      assert options[:url] == @unreachable
      assert options[:pool_size] == 2
      assert options[:ssl] == false
    end

    test "reads the address from the secrets of the application first" do
      directory =
        Path.join(System.tmp_dir!(), "oban-secrets-#{System.unique_integer([:positive])}")

      File.mkdir_p!(directory)
      File.write!(Path.join(directory, "DATABASE_URL"), "ecto://secret@db/myapp")
      on_exit(fn -> File.rm_rf!(directory) end)

      secrets = %Yaml.Secrets{
        adapter: Foundation.ConfigProvider.Secrets.Directory,
        path: directory
      }

      put_applications([
        application("myapp", env: ["DATABASE_URL=#{@unreachable}"], secrets: secrets)
      ])

      assert {:ok, options} = Targets.repo_options(Targets.target("myapp"))
      assert options[:url] == "ecto://secret@db/myapp"
    end

    test "reads the address from the environment of DeployEx last" do
      key = "OBAN_TEST_URL_#{System.unique_integer([:positive])}"
      System.put_env(key, "ecto://from-os@db/myapp")
      on_exit(fn -> System.delete_env(key) end)

      put_applications([application("myapp", oban: %Yaml.Oban{database_url_env: key})])

      assert {:ok, options} = Targets.repo_options(Targets.target("myapp"))
      assert options[:url] == "ecto://from-os@db/myapp"
    end

    test "says which variable is missing" do
      put_applications([application("myapp", oban: %Yaml.Oban{database_url_env: "NOT_SET_URL"})])

      assert {:error, message} = Targets.repo_options(Targets.target("myapp"))
      assert message =~ "NOT_SET_URL is not in the secrets of myapp"
    end

    test "checks the certificate of the server against the cacertfile" do
      oban = %Yaml.Oban{ssl: true, cacertfile: "/etc/ssl/db-ca.pem", pool_size: 4}

      put_applications([
        application("myapp", env: ["DATABASE_URL=ecto://u:p@db.example.com/myapp"], oban: oban)
      ])

      assert {:ok, options} = Targets.repo_options(Targets.target("myapp"))
      assert options[:pool_size] == 4
      assert options[:ssl][:verify] == :verify_peer
      assert options[:ssl][:cacertfile] == "/etc/ssl/db-ca.pem"
      assert options[:ssl][:server_name_indication] == ~c"db.example.com"
    end

    test "ssl without a cacertfile uses the certificates of the system" do
      put_applications([
        application("myapp", env: ["DATABASE_URL=#{@unreachable}"], oban: %Yaml.Oban{ssl: true})
      ])

      assert {:ok, options} = Targets.repo_options(Targets.target("myapp"))
      assert options[:ssl] == true
    end
  end

  describe "the Oban instance of a target" do
    test "has no queue, no plugin, no stager, and is never the leader" do
      put_applications([application("myapp", env: ["DATABASE_URL=#{@unreachable}"])])

      conf = "myapp" |> Targets.target() |> Target.oban_options() |> Oban.Config.new()

      assert conf.queues == []
      assert conf.plugins == []
      assert conf.stager in [false, nil]
      assert conf.peer == {Oban.Peers.Isolated, [leader?: false]}
      assert conf.engine == Engine
    end

    test "its engine fetches no job, so a queue started in it runs nothing" do
      meta = %{queue: "default", limit: 10}

      assert {:ok, {^meta, []}} = Engine.fetch_jobs(%Oban.Config{repo: nil}, meta, %{})
    end

    test "its engine is the engine of Oban for everything else" do
      delegated = Engine.__info__(:functions) -- [fetch_jobs: 3]

      assert Enum.sort(delegated) ==
               Enum.sort(Basic.__info__(:functions) -- [fetch_jobs: 3])
    end
  end

  describe "ensure_started/1" do
    @tag :capture_log
    test "refuses an application without an oban section" do
      put_applications([application("without", oban: nil)])

      assert {:error, "without has no oban section in the YAML"} =
               Targets.ensure_started("without")

      assert {:error, _reason} = Targets.ensure_started(nil)
    end

    test "starts the target once, and it is not the leader when its database is away" do
      put_applications([application("away", env: ["DATABASE_URL=#{@unreachable}"])])

      capture_log(fn ->
        assert {:ok, %{instance: instance} = target} = Targets.ensure_started("away")
        # Synchronous: left to retry in the background, it logs each attempt for as long
        # as the next test takes, same as Targets.stop/1's own doc says of a live target.
        on_exit(fn -> capture_log(fn -> Targets.stop(target) end) end)

        pid = Oban.whereis(instance)
        assert is_pid(pid)
        refute Oban.Peer.leader?(instance)

        # The same target, not a second one
        assert {:ok, ^target} = Targets.ensure_started("away")
        assert pid == Oban.whereis(instance)

        assert {:error, "The database does not answer: " <> _reason} = Targets.check(target)
        assert Targets.silent?(target)
      end)
    end

    test "open/1 stops a target whose database does not answer" do
      put_applications([application("down", env: ["DATABASE_URL=#{@unreachable}"])])

      capture_log(fn ->
        assert {:error, "The database does not answer: " <> _reason} = Targets.open("down")
        assert eventually(fn -> is_nil(Oban.whereis(Targets.instance("down"))) end)
        assert nil == Oban.Registry.whereis(Targets.instance("down"), Oban.Met)
      end)
    end

    test "starts the target again when the address changes" do
      put_applications([application("moved", env: ["DATABASE_URL=#{@unreachable}"])])

      capture_log(fn ->
        assert {:ok, %{instance: instance} = target} = Targets.ensure_started("moved")
        # Synchronous: left to retry in the background, it logs each attempt for as long
        # as the next test takes, same as Targets.stop/1's own doc says of a live target.
        on_exit(fn -> capture_log(fn -> Targets.stop(target) end) end)
        pid = Oban.whereis(instance)

        put_applications([
          application("moved", env: ["DATABASE_URL=ecto://postgres:postgres@127.0.0.1:1/other"])
        ])

        assert {:ok, _target} = Targets.ensure_started("moved")
        assert is_pid(Oban.whereis(instance))
        assert pid != Oban.whereis(instance)

        # And it has the metrics Oban Web waits for, its own and not the ones of the first
        Process.sleep(300)
        assert is_pid(Oban.Registry.whereis(instance, Oban.Met))
      end)
    end
  end

  describe "the resolver of Oban Web" do
    test "an admin acts, anyone else looks" do
      assert :all == Resolver.resolve_access(%{role: :admin, app: "myapp"})
      assert :read_only == Resolver.resolve_access(%{role: :read_only, app: "myapp"})
      assert :read_only == Resolver.resolve_access(nil)
    end

    test "a dashboard shows the instance of its application and no other" do
      put_applications([application("one"), application("two")])

      assert [DeployexWeb.Oban.Instance.One] == Resolver.resolve_instances(%{app: "one"})
      assert [DeployexWeb.Oban.Instance.Two] == Resolver.resolve_instances(%{app: "two"})
      assert [] == Resolver.resolve_instances(%{app: "three"})
      assert [] == Resolver.resolve_instances(nil)
    end
  end

  describe "the audit log" do
    test "logs who did what on which application, and not the page views" do
      user = %{name: "ana@example.com", app: "myapp"}

      log =
        capture_log(fn ->
          :telemetry.execute([:oban_web, :action, :stop], %{}, %{action: :cancel_jobs, user: user})

          :telemetry.execute([:oban_web, :action, :stop], %{}, %{action: :mount, user: user})
        end)

      assert log =~ "Oban Web: ana@example.com did cancel_jobs on myapp"
      refute log =~ "mount"
    end
  end

  # Oban takes up to five seconds to stop without a connection
  defp eventually(fun, tries \\ 80) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && eventually(fun, tries - 1)
    end
  end
end
