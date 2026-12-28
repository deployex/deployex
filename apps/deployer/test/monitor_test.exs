defmodule Deployer.MonitorTest do
  use ExUnit.Case, async: false

  # Monitor logs warnings for cases this suite exercises deliberately (e.g. a gone monitor) -
  # expected, but noisy.
  @moduletag :capture_log

  import Mox
  import Mock
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Fixture.Files, as: FixtureFiles
  alias Deployer.Monitor.Application, as: MonitorApp
  alias Deployer.Monitor.Service
  alias Foundation.Catalog
  alias Foundation.Fixture.Catalog, as: FixtureCatalog
  alias Foundation.Yaml.Readiness

  setup do
    FixtureCatalog.cleanup()
    name = "myelixir"
    sname = Catalog.create_sname(name)

    gleam_name = "mygleam"
    gleam_sname = Catalog.create_sname(gleam_name)

    erlang_name = "myerlang"
    erlang_sname = Catalog.create_sname(erlang_name)

    # Note: Monitors are Created by Engines, which assigns
    #       names as atoms
    _atom = String.to_atom(name)
    _atom = String.to_atom(gleam_name)
    _atom = String.to_atom(erlang_name)

    %{
      elixir_name: name,
      elixir_sname: sname,
      gleam_name: gleam_name,
      gleam_sname: gleam_sname,
      erlang_name: erlang_name,
      erlang_sname: erlang_sname,
      ports: [%{key: "PORT", base: 1000}]
    }
  end

  test "serving? counts a running instance and one in a hot upgrade's pre_commands" do
    assert Deployer.Monitor.serving?(%Deployer.Monitor{status: :running})

    assert Deployer.Monitor.serving?(%Deployer.Monitor{
             status: :pre_commands,
             current_pid: self()
           })

    refute Deployer.Monitor.serving?(%Deployer.Monitor{status: :pre_commands})
    refute Deployer.Monitor.serving?(%Deployer.Monitor{status: :starting, current_pid: self()})
    refute Deployer.Monitor.serving?(nil)
  end

  describe "Initialization tests" do
    @tag :capture_log
    test "init/1", %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> expect(:current_version_map, fn ^sname ->
        send(test_pid_process, {:handle_ref_event, test_event_ref})
        %Catalog.Version{}
      end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports
               })

      assert Process.alive?(pid)

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)

      refute Process.alive?(pid)
    end

    @tag :capture_log
    test "init/1 defaults readiness for a start argument built before the readiness upgrade", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> expect(:current_version_map, fn ^sname ->
        send(test_pid_process, {:handle_ref_event, test_event_ref})
        %Catalog.Version{}
      end)

      # A DynamicSupervisor restart after a relup passes the start argument the old code
      # built, before the readiness field existed
      old_service =
        %Service{name: name, sname: sname, language: "elixir", ports: ports}
        |> Map.drop([:readiness])
        |> Map.put(:timeout_app_ready, 30_000)

      assert {:ok, pid} = GenServer.start(MonitorApp, old_service, name: String.to_atom(sname))

      assert Process.alive?(pid)

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{readiness: %Readiness{}} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    test "Invalid sname" do
      assert %Deployer.Monitor{} = MonitorApp.state(:any)
    end

    @tag :capture_log
    test "Stop a monitor that is not running", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> expect(:current_version_map, fn ^sname ->
        send(test_pid_process, {:handle_ref_event, test_event_ref})
        %Catalog.Version{}
      end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports
               })

      assert Process.alive?(pid)

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)
      assert :ok = MonitorApp.stop_service(name, sname)
    end
  end

  describe "Running applications" do
    test "Running application - no executable path - elixir", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        # Wait for at least 2 tries
        called = Process.get("current_version_map", 0)
        Process.put("current_version_map", called + 1)

        if called > 0 do
          send(test_pid_process, {:handle_ref_event, test_event_ref})
        end

        %Catalog.Version{version: "1.0.0"}
      end)

      assert capture_log(fn ->
               assert {:ok, pid} =
                        MonitorApp.start_service(%Service{
                          name: name,
                          sname: sname,
                          language: "elixir",
                          ports: ports,
                          retry_delay_pre_commands: 10
                        })

               assert Process.alive?(pid)

               assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

               assert :ok = MonitorApp.stop_service(name, sname)
             end) =~
               "Version: 1.0.0 set but no /tmp/var/lib/deployex/service/#{name}/#{sname}/current/bin/#{name}"
    end

    test "Running application - a language with no adapter starts nothing and kills nothing",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      # The language of an application is read from the catalog: one that is configured
      # is given a language DeployEx has no adapter for
      applications = Application.fetch_env!(:foundation, :applications)

      on_exit(fn ->
        Application.put_env(:foundation, :applications, applications)
        Catalog.refresh_applications_cache()
      end)

      Application.put_env(
        :foundation,
        :applications,
        Enum.map(applications, fn
          %{name: ^name} = application -> %{application | language: "zig"}
          application -> application
        end)
      )

      Catalog.refresh_applications_cache()
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        send(test_pid_process, :version_read)
        %Catalog.Version{version: "1.0.0", name: name, sname: sname}
      end)

      # Nothing is started, and when it stops there is no leftover process to look for
      Host.CommanderMock
      |> expect(:run_link, 0, fn _command, _options -> {:ok, test_pid_process, 1} end)
      |> expect(:run, 0, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn _pid -> :ok end)

      assert capture_log(fn ->
               assert {:ok, pid} =
                        MonitorApp.start_service(%Service{
                          name: name,
                          sname: sname,
                          language: "zig",
                          ports: ports,
                          retry_delay_pre_commands: 10
                        })

               assert_receive :version_read, 1_000
               # The monitor answers, so it did not crash on the missing executable
               assert %{status: _status} = :sys.get_state(pid)
               assert Process.alive?(pid)

               assert :ok = MonitorApp.stop_service(name, sname)
             end) =~
               "Version: 1.0.0 set but the language of sname: #{sname} has no release DeployEx can run"
    end

    test "retry_run_service/1 starts a stuck instance with the language the YAML has now",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      applications = Application.fetch_env!(:foundation, :applications)

      on_exit(fn ->
        Application.put_env(:foundation, :applications, applications)
        Catalog.refresh_applications_cache()
      end)

      Application.put_env(
        :foundation,
        :applications,
        Enum.map(applications, fn
          %{name: ^name} = application -> %{application | language: "zig"}
          application -> application
        end)
      )

      Catalog.refresh_applications_cache()
      FixtureFiles.create_bin_files(sname)
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        send(test_pid_process, :version_read)
        %Catalog.Version{version: "1.0.0", name: name, sname: sname}
      end)

      Host.CommanderMock
      |> stub(:run_link, fn command, _options ->
        send(test_pid_process, {:started, command})
        {:ok, test_pid_process, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn _pid -> :ok end)

      capture_log(fn ->
        assert {:ok, _pid} =
                 MonitorApp.start_service(%Service{
                   name: name,
                   sname: sname,
                   language: "zig",
                   ports: ports,
                   readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                 })

        assert_receive :version_read, 1_000
        refute_receive {:started, _command}, 100

        # While the YAML still has that language there is nothing to try
        assert :ok = MonitorApp.retry_run_service(sname)
        refute_receive :version_read, 200

        # The YAML is corrected, as the config watcher would apply it
        Application.put_env(:foundation, :applications, applications)
        Catalog.refresh_applications_cache()

        assert :ok = MonitorApp.retry_run_service(sname)

        assert_receive {:started, command}, 1_000
        refute command =~ "Running not supported"
        assert command =~ "/bin/#{name} start"

        # It runs now, so one more call starts nothing
        assert_receive :version_read, 1_000
        assert :ok = MonitorApp.retry_run_service(sname)
        refute_receive :version_read, 200
        refute_receive {:started, _command}, 100

        assert :ok = MonitorApp.stop_service(name, sname)
      end)
    end

    test "retry_run_service/1 leaves an instance that waits for its release to its own timer",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        send(test_pid_process, :version_read)
        %Catalog.Version{version: "1.0.0", name: name, sname: sname}
      end)

      Host.CommanderMock
      |> expect(:run_link, 0, fn _command, _options -> {:ok, test_pid_process, 1} end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn _pid -> :ok end)

      capture_log(fn ->
        # No release on disk: the monitor tries again every retry_delay_pre_commands
        assert {:ok, _pid} =
                 MonitorApp.start_service(%Service{
                   name: name,
                   sname: sname,
                   language: "elixir",
                   ports: ports,
                   retry_delay_pre_commands: 5_000
                 })

        assert_receive :version_read, 1_000

        # A second run_service next to that timer could start the application twice
        assert :ok = MonitorApp.retry_run_service(sname)
        refute_receive :version_read, 300

        assert :ok = MonitorApp.stop_service(name, sname)
      end)
    end

    for {language, own_group?} <- [
          {"python", true},
          {"go", true},
          {"rust", true},
          {"nodejs", true},
          {"elixir", false}
        ] do
      test "Running application - #{language} is #{if own_group?, do: "", else: "not "}started " <>
             "in a process group of its own, from the root of its release",
           %{elixir_name: name, elixir_sname: sname, ports: ports} do
        language = unquote(language)
        applications = Application.fetch_env!(:foundation, :applications)

        on_exit(fn ->
          Application.put_env(:foundation, :applications, applications)
          Catalog.refresh_applications_cache()
        end)

        # The language of an application is read from the catalog
        Application.put_env(
          :foundation,
          :applications,
          Enum.map(applications, fn
            %{name: ^name} = application -> %{application | language: language}
            application -> application
          end)
        )

        Catalog.refresh_applications_cache()
        FixtureFiles.create_bin_files(sname)
        test_pid_process = self()

        Deployer.StatusMock
        |> stub(:current_version_map, fn ^sname ->
          %Catalog.Version{version: "1.0.0", name: name, sname: sname}
        end)

        Host.CommanderMock
        |> stub(:run_link, fn _command, options ->
          send(test_pid_process, {:started, options})
          {:ok, test_pid_process, 123_456}
        end)
        |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
        |> stub(:stop, fn _pid -> :ok end)

        capture_log(fn ->
          assert {:ok, _pid} =
                   MonitorApp.start_service(%Service{
                     name: name,
                     sname: sname,
                     language: language,
                     ports: ports,
                     readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                   })

          assert_receive {:started, options}, 1_000

          # What a plain OS process starts is stopped with it, and it finds its files from
          # the root of its release. A Beam release is started as it always was
          group = [{:group, 0}, :kill_group, {:cd, to_charlist(Catalog.current_path(sname))}]

          if unquote(own_group?) do
            assert Enum.all?(group, &(&1 in options))
          else
            refute Enum.any?(group, &(&1 in options))
          end

          assert :ok = MonitorApp.stop_service(name, sname)
        end)
      end
    end

    test "Running application - no executable path - gleam", %{
      gleam_name: name,
      gleam_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        # Wait for at least 2 tries
        called = Process.get("current_version_map", 0)
        Process.put("current_version_map", called + 1)

        if called > 0 do
          send(test_pid_process, {:handle_ref_event, test_event_ref})
        end

        %Catalog.Version{version: "1.0.0", name: name, sname: sname}
      end)

      assert capture_log(fn ->
               assert {:ok, pid} =
                        MonitorApp.start_service(%Service{
                          name: name,
                          sname: sname,
                          language: "gleam",
                          ports: ports,
                          retry_delay_pre_commands: 10
                        })

               assert Process.alive?(pid)

               assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

               assert :ok = MonitorApp.stop_service(name, sname)
             end) =~
               "Version: 1.0.0 set but no /tmp/var/lib/deployex/service/#{name}/#{sname}/current/erlang-shipment"
    end

    test "Running application - no executable path - erlang", %{
      erlang_name: name,
      erlang_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        # Wait for at least 2 tries
        called = Process.get("current_version_map", 0)
        Process.put("current_version_map", called + 1)

        if called > 0 do
          send(test_pid_process, {:handle_ref_event, test_event_ref})
        end

        %Catalog.Version{version: "1.0.0", sname: sname, name: name}
      end)

      assert capture_log(fn ->
               assert {:ok, pid} =
                        MonitorApp.start_service(%Service{
                          name: name,
                          sname: sname,
                          language: "erlang",
                          ports: ports,
                          retry_delay_pre_commands: 10
                        })

               assert Process.alive?(pid)

               assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

               assert :ok = MonitorApp.stop_service(name, sname)
             end) =~
               "Version: 1.0.0 set but no /tmp/var/lib/deployex/service/#{name}/#{sname}/current/bin/#{name}"
    end

    @tag :capture_log
    test "Running application - no pre_commands - elixir", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      MonitorApp.subscribe_new_deploy()

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running} = MonitorApp.state(sname)

      assert_receive {:new_deploy, _source_sname, _deploy_sname}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Stopping an application waits for it to be gone before it kills what is left", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, options ->
        send(test_pid_process, {:kill_timeout, options[:kill_timeout]})
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, 123_456}
      end)
      |> expect(:run, fn command, _options ->
        send(test_pid_process, {:stop_command, command})
        {:error, [exit_status: 256]}
      end)
      |> expect(:stop, fn ^test_pid_process ->
        send(test_pid_process, :asked_to_stop)
        :ok
      end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      # erlexec is told to kill later than the monitor does: five seconds, the default, and five
      assert_receive {:kill_timeout, 10}

      assert MonitorApp.shutdown_timeout_ms(sname) == 5_000
      assert :ok = MonitorApp.stop_service(name, sname)

      # Asked first, then one command that waits while the process is there and kills
      assert_receive :asked_to_stop
      assert_receive {:stop_command, command}
      assert command =~ "while [ $i -lt 25 ] && ps -ax | grep"
      assert command =~ "#{name}/#{sname}/current/erts-"
      assert command =~ "sleep 0.2"
      assert command =~ ~r/done; kill -9 /
    end

    @tag :capture_log
    test "A started application is pointed at its own crash dump path, by sname", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, options ->
        send(test_pid_process, {:env, options[:env]})
        {:ok, test_pid_process, 123_456}
      end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:env, env}
      assert {"ERL_CRASH_DUMP", Catalog.crash_dump_path(sname)} in env
    end

    @tag :capture_log
    test "An application with crash dumps disabled is started to write none, and its dumps " <>
           "are pruned to what it keeps",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)

      applications = Application.fetch_env!(:foundation, :applications)
      on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)

      Application.put_env(
        :foundation,
        :applications,
        Enum.map(applications, fn
          %{name: ^name} = application ->
            Map.put(application, :crash_dump, %Foundation.Yaml.CrashDump{enabled: false, keep: 1})

          application ->
            application
        end)
      )

      [older, newer] =
        for {suffix, mtime} <- [{"abc1", 1_700_000_000}, {"abc2", 1_700_000_001}] do
          path = Catalog.crash_dump_path("#{name}-#{suffix}")
          File.write!(path, "dump")
          File.touch!(path, mtime)
          path
        end

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, options ->
        send(test_pid_process, {:env, options[:env]})
        {:ok, test_pid_process, 123_456}
      end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:env, env}
      assert {"ERL_CRASH_DUMP_SECONDS", "0"} in env
      refute List.keymember?(env, "ERL_CRASH_DUMP", 0)

      refute File.exists?(older)
      assert File.exists?(newer)
    end

    @tag :capture_log
    test "A monitor that ends stops its application, with the time it has to stop", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, 123_456}
      end)
      |> expect(:run, fn command, _options ->
        send(test_pid_process, {:stop_command, command})
        {:ok, []}
      end)
      |> expect(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      # As when DeployEx stops: the supervisor ends the monitor, the application still runs
      ref = Process.monitor(pid)

      log =
        capture_log(fn ->
          GenServer.stop(pid, :shutdown)
          assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1_000
        end)

      assert_receive {:stop_command, command}
      assert command =~ "while [ $i -lt 25 ]"
      assert log =~ "did not stop in 5000 ms and was killed"
    end

    @tag :capture_log
    @tag :slow
    test "Running application - otp readiness waits for the boot of the node to finish",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)
      %{node: node} = Catalog.node_info(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options -> {:ok, test_pid_process, 123_456} end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      Foundation.RpcMock
      |> expect(:call, fn ^node, :init, :get_status, [], _timeout ->
        send(test_pid_process, :not_ready_answered)
        {:starting, :applications_loaded}
      end)
      |> expect(:call, fn ^node, :init, :get_status, [], _timeout ->
        send(test_pid_process, :ready_answered)
        {:started, :started}
      end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :otp, min_ready_ms: 10}
               })

      assert_receive :not_ready_answered, 1_000
      assert %{status: :starting} = MonitorApp.state(sname)

      assert_receive :ready_answered, 2_000
      assert :ok = wait_for_status(sname, :running)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    @tag :slow
    test "Running application - otp readiness that never passes stays starting",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_pid_process = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options -> {:ok, test_pid_process, 123_456} end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      Foundation.RpcMock
      |> stub(:call, fn _node, :init, :get_status, [], _timeout ->
        send(test_pid_process, :probed)
        {:badrpc, :nodedown}
      end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :otp, min_ready_ms: 10}
               })

      # Asked again after the first answer, and it is still not reported as running
      assert_receive :probed, 1_000
      assert_receive :probed, 2_000
      assert %{status: :starting, consecutive_crash_count: 0} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Running application - elixir start command sets RELEASE_COOKIE",
         %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn command, _options ->
        send(test_pid_process, {:start_command, command})
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 env: ["RELEASE_COOKIE=app-cookie"],
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:start_command, command}, 1_000

      # The DeployEx cookie is a quoted default. The app's own env comes after it and wins.
      {default_at, _} = :binary.match(command, "export RELEASE_COOKIE='cookie'\n")
      {app_env_at, _} = :binary.match(command, "export RELEASE_COOKIE='app-cookie'")
      assert default_at < app_env_at

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    for language <- ["elixir", "erlang", "gleam"] do
      @tag :capture_log
      test "Running application - #{language} start command quotes env values and the cookie",
           context do
        language = unquote(language)
        name = context[:"#{language}_name"]
        sname = context[:"#{language}_sname"]
        test_pid_process = self()
        FixtureFiles.create_bin_files(language, sname)

        Deployer.StatusMock
        |> stub(:current_version_map, fn ^sname ->
          %Catalog.Version{version: "1.0.0", sname: sname, name: name}
        end)

        Host.CommanderMock
        |> expect(:run_link, fn command, _options ->
          send(test_pid_process, {:start_command, command})
          {:ok, test_pid_process, 123_456}
        end)
        |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
        |> stub(:stop, fn ^test_pid_process -> :ok end)

        assert {:ok, _pid} =
                 MonitorApp.start_service(%Service{
                   name: name,
                   sname: sname,
                   language: language,
                   ports: context.ports,
                   env: [
                     "TEST_SPACES=a b",
                     "TEST_SHELL=p$ss;(x)",
                     "TEST_QUOTE=it's",
                     "TEST_EQUALS=k=v"
                   ],
                   readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                 })

        assert_receive {:start_command, command}, 1_000

        # Run the generated export line in a real shell and read the values back
        [export_line] = command |> String.split("\n") |> Enum.filter(&(&1 =~ "TEST_SPACES"))

        {output, 0} =
          System.cmd("sh", [
            "-c",
            export_line <>
              ~s(; printf '%s|%s|%s|%s' "$TEST_SPACES" "$TEST_SHELL" "$TEST_QUOTE" "$TEST_EQUALS")
          ])

        assert output == "a b|p$ss;(x)|it's|k=v"

        if language == "gleam",
          do: assert(command =~ "-setcookie 'cookie'"),
          else: assert(command =~ "export RELEASE_COOKIE='cookie'\n")

        # The limit of open files is capped before anything else of the command. Run in a
        # real shell, the line keeps a limit that is below the cap
        [limit_line | _rest] = command |> String.split("\n") |> Enum.map(&String.trim/1)
        assert limit_line =~ "ulimit -n 1048576"

        {output, 0} = System.cmd("sh", ["-c", "ulimit -n 256; #{limit_line}; ulimit -n"])
        assert String.trim(output) == "256"

        assert :ok = MonitorApp.stop_service(name, sname)
      end
    end

    for language <- ["elixir", "erlang", "gleam"] do
      @tag :capture_log
      test "Running application - #{language} start command unsets DeployEx's variables",
           context do
        language = unquote(language)
        name = context[:"#{language}_name"]
        sname = context[:"#{language}_sname"]
        test_pid_process = self()
        FixtureFiles.create_bin_files(language, sname)

        Deployer.StatusMock
        |> stub(:current_version_map, fn ^sname ->
          %Catalog.Version{version: "1.0.0", sname: sname, name: name}
        end)

        Host.CommanderMock
        |> expect(:run_link, fn command, _options ->
          send(test_pid_process, {:start_command, command})
          {:ok, test_pid_process, 123_456}
        end)
        |> stub(:run, fn _command, _options -> {:ok, test_pid_process} end)
        |> stub(:stop, fn ^test_pid_process -> :ok end)

        assert {:ok, _pid} =
                 MonitorApp.start_service(%Service{
                   name: name,
                   sname: sname,
                   language: language,
                   ports: context.ports,
                   readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                 })

        assert_receive {:start_command, command}, 1_000

        # Run the generated unset lines in a shell that has DeployEx's variables
        unset_lines = command |> String.split("\n") |> Enum.filter(&(&1 =~ ~r/^unset /))

        {output, 0} =
          System.cmd(
            "sh",
            ["-c", Enum.join(unset_lines ++ ["env | grep -E '^(DEPLOYEX_|KEEP_ME=)'"], "\n")],
            env: [
              {"DEPLOYEX_SECRET_KEY_BASE", "secret"},
              {"DEPLOYEX_CONFIG_YAML_PATH", "/etc/deployex.yaml"},
              {"KEEP_ME", "1"}
            ]
          )

        assert output == "KEEP_ME=1\n"

        assert :ok = MonitorApp.stop_service(name, sname)
      end
    end

    @tag :capture_log
    test "Running application - no pre_commands - gleam", %{
      gleam_sname: sname,
      gleam_name: name,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      language = "gleam"
      FixtureFiles.create_bin_files(language, sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", sname: sname, name: name}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: language,
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Running application - no pre_commands - erlang", %{
      erlang_sname: sname,
      erlang_name: name,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      language = "erlang"
      FixtureFiles.create_bin_files(language, sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", sname: sname, name: name}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: language,
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Running application with pre_commands - elixir", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      pre_commands = ["eval command1", "eval command2"]
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: pre_commands}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        send(test_pid_process, {:handle_ref_event, test_event_ref})
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, 3, fn commands, options ->
        if commands =~ "eval command1" or commands =~ "eval command2" do
          assert {:cd, to_charlist(Catalog.current_path(sname))} in options
        end

        assert commands =~ "eval command1" or commands =~ "eval command2" or commands =~ "kill -9"
        {:ok, test_pid_process}
      end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    for language <- ["erlang", "gleam"] do
      test "Running application with pre_commands - #{language}", context do
        language = unquote(language)
        name = context[:"#{language}_name"]
        sname = context[:"#{language}_sname"]
        ports = context.ports
        test_event_ref = make_ref()
        test_pid_process = self()
        os_pid = 123_456
        pre_commands = ["./migrate.sh create", "./migrate.sh migrate"]

        FixtureFiles.create_bin_files(language, sname)

        Deployer.StatusMock
        |> stub(:current_version_map, fn ^sname ->
          %Catalog.Version{version: "1.0.0", pre_commands: pre_commands, sname: sname, name: name}
        end)

        Host.CommanderMock
        |> expect(:run_link, fn _command, _options ->
          send(test_pid_process, {:handle_ref_event, test_event_ref})
          {:ok, test_pid_process, os_pid}
        end)
        |> expect(:run, 3, fn commands, options ->
          if commands =~ "./migrate.sh create" or commands =~ "./migrate.sh migrate" do
            refute commands =~ "not supported"
            assert {:cd, to_charlist(Catalog.current_path(sname))} in options
          end

          assert commands =~ "./migrate.sh create" or commands =~ "./migrate.sh migrate" or
                   commands =~ "kill -9"

          {:ok, test_pid_process}
        end)
        |> stub(:stop, fn ^test_pid_process -> :ok end)

        assert {:ok, _pid} =
                 MonitorApp.start_service(%Service{
                   name: name,
                   sname: sname,
                   language: language,
                   ports: ports,
                   readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                 })

        assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

        assert :ok = MonitorApp.stop_service(name, sname)
      end
    end

    @tag :capture_log
    test "Error trying to run the application with pre-commands failing - elixir", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      pre_commands = ["eval command1", "eval command2"]
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: pre_commands}
      end)

      Host.CommanderMock
      |> expect(:run_link, 0, fn _command, _options ->
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, 2, fn commands, _options ->
        if commands =~ "eval command2" do
          send(test_pid_process, {:handle_ref_event, test_event_ref})
          {:error, :command_failed}
        else
          {:ok, test_pid_process}
        end
      end)
      |> expect(:stop, 0, fn _pid -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    @tag :slow
    test "pre_commands that pass after a failure clear the failed list for the next run", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_pid = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: ["eval Migrate.run"]}
      end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options -> {:ok, test_pid, 123_456} end)
      |> stub(:run, fn command, _options ->
        if command =~ "eval Migrate.run" do
          attempt = Process.get(:attempt, 0) + 1
          Process.put(:attempt, attempt)
          # What the status reads while this attempt runs
          send(test_pid, {:during, attempt, MonitorApp.state(sname)})
          if attempt == 1, do: {:error, [exit_status: 256]}, else: {:ok, test_pid}
        else
          {:ok, test_pid}
        end
      end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10},
                 retry_delay_pre_commands: 10
               })

      assert_receive {:during, 1, %{status: :pre_commands, reported_pre_commands: []}}, 1_000

      assert_receive {:during, 2,
                      %{status: :pre_commands, reported_pre_commands: ["eval Migrate.run"]}},
                     1_000

      # A restart runs them again, and that run has no failure yet
      Process.sleep(100)
      assert :ok = MonitorApp.restart(sname)
      assert_receive {:during, 3, %{status: :pre_commands, reported_pre_commands: []}}, 3_000

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Check the application doesn't change to running with invalid ref", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, fn _command, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      send(pid, {:check_running, test_pid_process, "invalid-sname"})

      :timer.sleep(100)

      assert %{status: :starting, started_at: %DateTime{}} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Pre-commands run one after the other and the result arrives as a message", context do
      test_pid = self()

      monitor =
        start_running_monitor(context, fn command ->
          send(test_pid, {:ran, command})
          exit_pre_command(:normal)
        end)

      assert {:ok, ref} =
               MonitorApp.start_pre_commands(context.elixir_sname, ["eval one", "eval two"], :new)

      # the worker learns the run started before the result
      assert_receive {:pre_commands_started, ^ref}, 1_000
      assert_receive {:pre_commands_result, ^ref, {:ok, ["eval one", "eval two"]}}, 1_000

      # its own process group, so a stop also ends the BEAM that `bin/app eval` starts
      assert_received {:pre_command_options, options}
      assert {:group, 0} in options and :kill_group in options

      # a hot upgrade's pre-commands run against the newly-unpacked release, not the one
      # currently running
      assert {:cd, to_charlist(Catalog.new_path(context.elixir_sname))} in options

      assert_received {:ran, first}
      assert_received {:ran, second}
      assert first =~ "eval one" and second =~ "eval two"

      assert %{pre_commands_run: nil} = :sys.get_state(monitor)
      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A failing pre_command returns an error and keeps the application running", context do
      test_pid = self()

      monitor =
        start_running_monitor(context, fn command ->
          send(test_pid, {:ran, command})
          exit_pre_command({:exit_status, 256})
        end)

      %{current_pid: app_pid} = :sys.get_state(monitor)

      log =
        capture_log(fn ->
          assert {:ok, ref} =
                   MonitorApp.start_pre_commands(
                     context.elixir_sname,
                     ["eval failing_cmd", "eval never_runs"],
                     :new
                   )

          assert_receive {:pre_commands_result, ^ref, {:error, :pre_commands}}, 1_000
          send(self(), {:result_ref, ref})
        end)

      assert log =~ "Error running pre-command: eval failing_cmd"
      assert_received {:result_ref, ref}
      assert_received {:ran, _failing}
      refute_received {:ran, _never_runs}

      # a crash here would take the running application down with the monitor
      refute_received {:DOWN, ^ref, :process, _pid, _reason}
      assert %{current_pid: ^app_pid, pre_commands_run: nil} = :sys.get_state(monitor)
      assert %{status: :running} = MonitorApp.state(context.elixir_sname)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A pre-command that cannot start returns an error", context do
      start_running_monitor(context, fn _command -> {:error, :enoent} end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval x"], :new)
      assert_receive {:pre_commands_result, ^ref, {:error, :pre_commands}}, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "The monitor answers while a pre-command runs, and a second request is busy", context do
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)

      assert %{pre_commands_run: %{ref: ^ref}} = :sys.get_state(monitor, 100)
      assert %{status: :pre_commands} = MonitorApp.state(context.elixir_sname)

      assert {:ok, ref2} =
               MonitorApp.start_pre_commands(context.elixir_sname, ["eval other"], :new)

      assert_receive {:pre_commands_result, ^ref2, {:error, :busy}}, 1_000
      refute_received {:pre_commands_result, ^ref, _result}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "Cancel stops the running pre-command and sends no result", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> stub(:stop, fn pid ->
        send(test_pid, {:stopped, pid})
        :ok
      end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
      %{pre_commands_run: %{os_pid: os_pid}} = :sys.get_state(monitor)

      assert :ok = MonitorApp.cancel_pre_commands(context.elixir_sname, ref)

      assert_receive {:stopped, ^os_pid}, 1_000
      assert %{pre_commands_run: nil} = :sys.get_state(monitor)
      refute_received {:pre_commands_result, ^ref, _result}

      # a cancel for a request that is gone changes nothing
      assert :ok = MonitorApp.cancel_pre_commands(context.elixir_sname, make_ref())
      assert %{pre_commands_run: nil} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "Stopping the monitor stops a running pre-command", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> stub(:stop, fn pid ->
        send(test_pid, {:stopped, pid})
        :ok
      end)

      assert {:ok, _ref} =
               MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)

      %{pre_commands_run: %{os_pid: os_pid}} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
      assert_receive {:stopped, ^os_pid}, 1_000
    end

    @tag :capture_log
    test "A run is stopped when the process that asked for it exits", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> stub(:stop, fn pid ->
        send(test_pid, {:stopped, pid})
        :ok
      end)

      requester =
        spawn(fn ->
          {:ok, _ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
          send(test_pid, :requested)
          receive do: (:exit -> :ok)
        end)

      assert_receive :requested, 1_000
      %{pre_commands_run: %{os_pid: os_pid}} = :sys.get_state(monitor)

      send(requester, :exit)

      assert_receive {:stopped, ^os_pid}, 1_000
      assert %{pre_commands_run: nil} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A restart asked for during a run waits until the run ends", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> stub(:stop, fn pid ->
        send(test_pid, {:stopped, pid})
        :ok
      end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
      %{pre_commands_run: %{os_pid: os_pid, exec_pid: exec_pid}} = :sys.get_state(monitor)

      assert :ok = MonitorApp.restart(context.elixir_sname)
      refute_receive {:stopped, _app_pid}, 100

      # the command ends, then the restart runs
      send(monitor, {:DOWN, os_pid, :process, exec_pid, :normal})

      # the pre_commands ran and the app is restarting, so the worker waits instead of upgrading
      assert_receive {:pre_commands_result, ^ref, {:error, :app_down}}, 1_000
      assert_receive {:stopped, ^test_pid}, 1_000
      assert %{force_restart_count: 1, pre_commands_run: nil} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "An application that exits during a run gets an app_down reply, not a result", context do
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
      %{current_pid: app_pid, pre_commands_run: run} = :sys.get_state(monitor)

      # the app crashes, then the command ends before the crash restart runs
      send(monitor, {:EXIT, app_pid, {:exit_status, 256}})
      send(monitor, {:DOWN, run.os_pid, :process, run.exec_pid, :normal})

      # the pre_commands ran, so the reply is not busy, which would make the worker run them again
      assert_receive {:pre_commands_result, ^ref, {:error, :app_down}}, 1_000

      # a request while the application is down ran nothing, so it is busy
      assert {:ok, ref2} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval x"], :new)
      assert_receive {:pre_commands_result, ^ref2, {:error, :busy}}, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "An instance keeps its latest restarts, newest first, with their cause", context do
      monitor = start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)
      %{current_pid: app_pid} = :sys.get_state(monitor)

      assert :ok =
               MonitorApp.restart(context.elixir_sname, cause: :watchdog, detail: "process 91%")

      assert %{
               force_restart_count: 1,
               watchdog_restart_count: 1,
               restarts: [%{cause: :watchdog, detail: "process 91%", at: %DateTime{}}]
             } = :sys.get_state(monitor)

      # The instance runs again, then crashes
      :sys.replace_state(monitor, &%{&1 | current_pid: app_pid})
      send(monitor, {:EXIT, app_pid, {:exit_status, 256}})

      assert %{restarts: [%{cause: :crash, detail: nil}, %{cause: :watchdog}]} =
               :sys.get_state(monitor)

      # An operator restart counts apart from the watchdog's, and only the latest 10 stay
      old = for _ <- 1..10, do: %{at: ~U[2026-10-01 00:00:00Z], cause: :crash, detail: nil}
      :sys.replace_state(monitor, &%{&1 | current_pid: app_pid, restarts: old})
      assert :ok = MonitorApp.restart(context.elixir_sname)

      assert %{watchdog_restart_count: 1, force_restart_count: 2, restarts: restarts} =
               :sys.get_state(monitor)

      assert [%{cause: :operator} | _] = restarts
      assert length(restarts) == 10

      # A restart the liveness probe asked for has a count of its own too
      :sys.replace_state(monitor, &%{&1 | current_pid: app_pid})

      assert :ok =
               MonitorApp.restart(context.elixir_sname,
                 cause: :liveness,
                 detail: "failed 3 liveness probes"
               )

      assert %{
               liveness_restart_count: 1,
               watchdog_restart_count: 1,
               force_restart_count: 3,
               restarts: [%{cause: :liveness, detail: "failed 3 liveness probes"} | _]
             } = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A request while a restart is starting the application is busy", context do
      start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)

      assert :ok = MonitorApp.restart(context.elixir_sname)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval x"], :new)
      assert_receive {:pre_commands_result, ^ref, {:error, :busy}}, 500

      # before the restart starts the application again
      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A call from a worker of the previous version still runs its pre_commands", context do
      monitor = start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)

      # the old worker installs after this reply, so the migration has to run first. It calls the
      # public function, which runs the newest code
      assert {:ok, ["eval x"]} =
               MonitorApp.run_pre_commands(context.elixir_sname, ["eval x"], :new)

      assert Process.alive?(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A failing call from a worker of the previous version stops the monitor", context do
      test_pid = self()

      monitor =
        start_running_monitor(context, fn _command -> exit_pre_command({:exit_status, 256}) end)

      # the old call runs its commands with :sync, here the migration fails. The supervisor then
      # starts the monitor again, and it starts the application again
      Host.CommanderMock
      |> stub(:run, fn command, _options ->
        if command =~ "eval failing", do: {:error, [exit_status: 256]}, else: {:ok, test_pid}
      end)
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started_again)
        {:ok, test_pid, 654_321}
      end)

      mref = Process.monitor(monitor)

      # the old worker installs whatever the reply says, so only a stop keeps the release out,
      # as the MatchError did before
      assert {:error, :pre_commands} =
               MonitorApp.run_pre_commands(context.elixir_sname, ["eval failing"], :new)

      assert_receive {:DOWN, ^mref, :process, ^monitor, :pre_commands_failed}, 1_000
      assert_receive :started_again, 2_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    @tag :slow
    test "An application that stops by itself, with no error, is started again", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)
      %{current_pid: app_pid} = :sys.get_state(monitor)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started_again)
        {:ok, test_pid, 654_321}
      end)

      # What a node that called System.stop/0, or was sent a SIGTERM, leaves behind
      send(monitor, {:EXIT, app_pid, :normal})

      assert_receive :started_again, 5_000

      assert %{
               crash_restart_count: 1,
               force_restart_count: 0,
               restarts: [%{cause: :crash, detail: "stopped by itself"}]
             } = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :slow
    test "An application that DeployEx stopped is not started again when it exits", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)
      %{current_pid: app_pid} = :sys.get_state(monitor)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started_again)
        {:ok, test_pid, 654_321}
      end)

      # The request alone, without the supervisor ending the monitor as stop_service/2 does
      assert :ok = GenServer.call(monitor, :stop_service)
      send(monitor, {:EXIT, app_pid, :normal})

      refute_receive :started_again, 3_000
      assert %{current_pid: nil, crash_restart_count: 0} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :slow
    test "A restart does not count the stopped application as a crash", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> exit_pre_command(:normal) end)
      %{current_pid: app_pid} = :sys.get_state(monitor)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started_again)
        {:ok, test_pid, 654_321}
      end)

      assert :ok = MonitorApp.restart(context.elixir_sname)

      # the application that the restart stopped reports its exit
      send(monitor, {:EXIT, app_pid, {:exit_status, 143}})

      # one start from the restart, and no second one from a crash backoff
      assert_receive :started_again, 2_000
      refute_receive :started_again, 2_500

      assert %{crash_restart_count: 0, force_restart_count: 1} = :sys.get_state(monitor)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A crash restart during a run waits until the run ends", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        send(test_pid, :started_again)
        {:ok, test_pid, 654_321}
      end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
      %{pre_commands_run: %{os_pid: os_pid, exec_pid: exec_pid}} = :sys.get_state(monitor)

      send(monitor, {:run_service, context.elixir_sname})
      refute_receive :started_again, 200

      send(monitor, {:DOWN, os_pid, :process, exec_pid, :normal})

      # the pre_commands ran and the app is restarting, so the worker waits instead of upgrading
      assert_receive {:pre_commands_result, ^ref, {:error, :app_down}}, 1_000
      assert_receive :started_again, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A deferred restart is skipped when the application is already down", context do
      test_pid = self()
      monitor = start_running_monitor(context, fn _command -> running_pre_command() end)

      Host.CommanderMock
      |> stub(:stop, fn pid ->
        send(test_pid, {:stopped, pid})
        :ok
      end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval slow"], :new)
      %{pre_commands_run: %{os_pid: os_pid, exec_pid: exec_pid}} = :sys.get_state(monitor)

      assert :ok = MonitorApp.restart(context.elixir_sname)

      # the application exits before the run ends
      send(monitor, {:EXIT, test_pid, :crashed})
      send(monitor, {:DOWN, os_pid, :process, exec_pid, :normal})

      # the pre_commands ran and the app is down, so the worker waits instead of upgrading
      assert_receive {:pre_commands_result, ^ref, {:error, :app_down}}, 1_000
      refute_receive {:stopped, nil}, 200
      assert %{force_restart_count: 0, pre_commands_run: nil} = :sys.get_state(monitor)
      assert Process.alive?(monitor)

      # before the crash backoff starts the application again
      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A monitor state without the run field from an older version accepts a request",
         context do
      test_pid = self()

      monitor =
        start_running_monitor(context, fn command ->
          send(test_pid, {:ran, command})
          exit_pre_command(:normal)
        end)

      # a relup that could not suspend the monitor leaves its old state in place
      :sys.replace_state(monitor, &Map.delete(&1, :pre_commands_run))

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval one"], :new)
      assert_receive {:pre_commands_result, ^ref, {:ok, ["eval one"]}}, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    test "A pre_command request for a monitor that is not running returns an error" do
      sname = "myelixir-notrunning"
      _atom = String.to_atom(sname)

      assert {:error, :not_running} =
               MonitorApp.start_pre_commands(sname, ["eval Migrate.run"], :new)
    end

    test "code_change adds the new fields to a state from an older version" do
      state = %Deployer.Monitor{sname: "myelixir-abc"}

      old_state =
        state
        |> Map.drop([
          :pre_commands_run,
          :reported_pre_commands,
          :started_at,
          :last_crash_at,
          :readiness
        ])
        |> Map.put(:timeout_app_ready, %Readiness{}.min_ready_ms)

      assert {:ok, ^state} = MonitorApp.code_change("0.10.0", old_state, [])

      # A running instance keeps its start time, taken from start_time
      start_time = System.monotonic_time()
      old_state = Map.put(old_state, :start_time, start_time)

      assert {:ok, %{started_at: %DateTime{} = started_at}} =
               MonitorApp.code_change("0.10.0", old_state, [])

      assert DateTime.diff(DateTime.utc_now(), started_at) in 0..1
    end

    @tag :capture_log
    test "Restart Application if EXIT message is received", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, 1, fn _commands, _options ->
        Process.send_after(test_pid_process, {:handle_restart_event, test_event_ref}, 100)
        {:ok, test_pid_process}
      end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running, crash_restart_count: 0} = MonitorApp.state(sname)

      send(pid, {:EXIT, test_pid_process, :forcing_restart})

      assert_receive {:handle_restart_event, ^test_event_ref}, 1_000

      # Check restart was increased, with the time of the crash
      assert %{status: :running, crash_restart_count: 1, last_crash_at: %DateTime{} = crashed_at} =
               MonitorApp.state(sname)

      assert DateTime.diff(DateTime.utc_now(), crashed_at) in 0..2

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    @tag :slow
    test "consecutive_crash_count resets to 0 after application reports running", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> stub(:run, fn _commands, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running, crash_restart_count: 0, consecutive_crash_count: 0} =
               MonitorApp.state(sname)

      # Crash the application
      send(pid, {:EXIT, test_pid_process, :forcing_restart})

      # Wait for the backoff (2 * 1 * 1000 = 2000ms) plus margin for check_running
      :timer.sleep(2_500)

      # After the restart and check_running fires, the backoff counter resets while
      # the lifetime crash_restart_count is preserved
      assert %{status: :running, crash_restart_count: 1, consecutive_crash_count: 0} =
               MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "Don't restart Application if EXIT message is not valid", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> stub(:run, fn _commands, _options -> {:ok, test_pid_process} end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running, crash_restart_count: 0} = MonitorApp.state(sname)

      send(pid, {:EXIT, nil, :forcing_restart})
      send(pid, {:EXIT, nil, :normal})

      # Check restart was NOT incremented
      assert %{status: :running, crash_restart_count: 0} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    test "Force Restart the Application with pre-commands", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      pre_commands = ["eval command1", "eval command2"]
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: pre_commands}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        send(test_pid_process, {:handle_ref_event, test_event_ref})
        {:ok, test_pid_process, os_pid}
      end)
      # the two pre_commands and the restart's cleanup. The stop right after the restart finds
      # the application already stopped, so it runs no second cleanup
      |> expect(:run, 3, fn commands, _options ->
        assert commands =~ "eval command1" or commands =~ "eval command2" or commands =~ "kill -9"
        {:ok, test_pid_process}
      end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert capture_log(fn ->
               assert {:ok, _pid} =
                        MonitorApp.start_service(%Service{
                          name: name,
                          sname: sname,
                          language: "elixir",
                          ports: ports,
                          readiness: %Readiness{type: :timeout, min_ready_ms: 10}
                        })

               assert {:error, :application_is_not_running} = MonitorApp.restart(sname)

               assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

               assert :ok = MonitorApp.restart(sname)

               assert :ok = MonitorApp.stop_service(name, sname)
             end) =~ "Restart requested for sname: #{sname}"
    end

    @tag :capture_log
    test "Ignore cleanup beam command", %{elixir_name: name, elixir_sname: sname, ports: ports} do
      test_event_ref = make_ref()
      test_pid_process = self()
      os_pid = 123_456
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0"}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, _options ->
        # Wait a timer greater than min_ready_ms to guarantee app is in the
        # running state
        Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
        {:ok, test_pid_process, os_pid}
      end)
      |> expect(:run, 1, fn commands, _options ->
        assert commands =~ "kill -9"

        {:error, :beam_cleanup_error}
      end)
      |> stub(:stop, fn ^test_pid_process -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10}
               })

      assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

      assert %{status: :running} = MonitorApp.state(sname)

      assert :ok = MonitorApp.stop_service(name, sname)
    end
  end

  describe "Pre-command failed notification" do
    setup do
      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("pre_command_failed")
      )
    end

    @tag :capture_log
    test "A failing hot upgrade pre_command is reported", context do
      start_running_monitor(context, fn _command -> exit_pre_command({:exit_status, 256}) end)

      assert {:ok, ref} =
               MonitorApp.start_pre_commands(context.elixir_sname, ["eval Migrate.run"], :new)

      assert_receive {:pre_commands_result, ^ref, {:error, :pre_commands}}, 1_000

      assert_receive {"pre_command_failed", payload}, 1_000
      assert payload.node == node()
      assert payload.name == context.elixir_name
      assert payload.sname == context.elixir_sname
      assert payload.command == "eval Migrate.run"
      # a string, so every adapter can encode it
      assert payload.reason == "{:exit_status, 256}"

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "A hot upgrade pre_command that cannot start is reported", context do
      start_running_monitor(context, fn _command -> {:error, :enoent} end)

      assert {:ok, ref} = MonitorApp.start_pre_commands(context.elixir_sname, ["eval x"], :new)
      assert_receive {:pre_commands_result, ^ref, {:error, :pre_commands}}, 1_000

      assert_receive {"pre_command_failed", %{command: "eval x", reason: ":enoent"}}, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    @tag :slow
    test "A start up pre_command that keeps failing is reported once per failure streak", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_pid = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: ["eval Migrate.run"]}
      end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options -> {:ok, test_pid, 123_456} end)
      |> stub(:run, fn command, _options ->
        if command =~ "eval Migrate.run" do
          # runs in the monitor, which retries until the fourth attempt passes
          attempt = Process.get(:attempt, 0) + 1
          Process.put(:attempt, attempt)
          send(test_pid, {:attempt, attempt})

          if attempt == 4, do: {:ok, test_pid}, else: {:error, [exit_status: 256]}
        else
          {:ok, test_pid}
        end
      end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 readiness: %Readiness{type: :timeout, min_ready_ms: 10},
                 retry_delay_pre_commands: 10
               })

      assert_receive {"pre_command_failed", payload}, 1_000
      assert payload.sname == sname
      assert payload.command == "eval Migrate.run"
      assert payload.reason == "[exit_status: 256]"

      # the retries that fail again before the pass send nothing
      assert_receive {:attempt, 4}, 1_000
      refute_received {"pre_command_failed", _payload}

      # the app started, so a failure on its next start begins a new streak
      assert :ok = MonitorApp.restart(sname)
      assert_receive {"pre_command_failed", %{sname: ^sname}}, 2_000

      assert_receive {:attempt, 7}, 1_000
      refute_received {"pre_command_failed", _payload}

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "A retry that fails on another pre_command reports that command, once per run", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_pid = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: ["eval Seed.run", "eval Migrate.run"]}
      end)

      Host.CommanderMock
      |> stub(:run, fn command, _options ->
        cond do
          # flaky: fails on every other attempt, so the failing command alternates
          command =~ "eval Seed.run" ->
            attempt = Process.get(:seed_attempt, 0) + 1
            Process.put(:seed_attempt, attempt)
            if rem(attempt, 2) == 1, do: {:error, [exit_status: 256]}, else: {:ok, test_pid}

          command =~ "eval Migrate.run" ->
            attempt = Process.get(:migrate_attempt, 0) + 1
            Process.put(:migrate_attempt, attempt)
            send(test_pid, {:migrate_attempt, attempt})
            {:error, [exit_status: 256]}

          true ->
            {:ok, test_pid}
        end
      end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 retry_delay_pre_commands: 10
               })

      assert_receive {"pre_command_failed", %{command: "eval Seed.run"}}, 1_000
      assert_receive {"pre_command_failed", %{command: "eval Migrate.run"}}, 1_000

      # the retries that fail on a pre_command already reported send nothing
      assert_receive {:migrate_attempt, 4}, 1_000
      refute_received {"pre_command_failed", _payload}

      assert :ok = MonitorApp.stop_service(name, sname)
    end

    @tag :capture_log
    test "A monitor state without the reported field from an older version reports once more", %{
      elixir_name: name,
      elixir_sname: sname,
      ports: ports
    } do
      test_pid = self()
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn ^sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: ["eval Migrate.run"]}
      end)

      Host.CommanderMock
      |> stub(:run, fn command, _options ->
        if command =~ "eval Migrate.run" do
          attempt = Process.get(:attempt, 0) + 1
          Process.put(:attempt, attempt)
          send(test_pid, {:attempt, attempt})
          {:error, [exit_status: 256]}
        else
          {:ok, test_pid}
        end
      end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, monitor} =
               MonitorApp.start_service(%Service{
                 name: name,
                 sname: sname,
                 language: "elixir",
                 ports: ports,
                 retry_delay_pre_commands: 10
               })

      assert_receive {"pre_command_failed", _payload}, 1_000
      assert_receive {:attempt, 2}, 1_000

      # a relup that could not suspend the monitor leaves its old state in place
      :sys.replace_state(monitor, &Map.delete(&1, :reported_pre_commands))

      # the monitor keeps running, reports once more and stores the field again
      assert_receive {"pre_command_failed", %{command: "eval Migrate.run"}}, 1_000
      assert %{reported_pre_commands: ["eval Migrate.run"]} = :sys.get_state(monitor)

      assert_receive {:attempt, 10}, 1_000
      refute_received {"pre_command_failed", _payload}

      assert :ok = MonitorApp.stop_service(name, sname)
    end
  end

  test "Adapter function test", %{
    elixir_name: name,
    elixir_sname: sname,
    ports: ports
  } do
    Deployer.MonitorMock
    |> expect(:start_service, fn _service -> {:ok, self()} end)
    |> expect(:stop_service, fn _name, _sname -> :ok end)
    |> expect(:state, fn _sname -> {:ok, %{}} end)
    |> expect(:restart, fn _sname, [] -> :ok end)
    |> expect(:run_pre_commands, fn _sname, cmds, _new_or_current -> {:ok, cmds} end)
    |> expect(:start_pre_commands, fn _sname, _cmds, _new_or_current -> {:ok, make_ref()} end)
    |> expect(:cancel_pre_commands, fn _sname, _ref -> :ok end)

    assert {:ok, _pid} =
             Deployer.Monitor.start_service(%Service{
               name: name,
               sname: sname,
               language: "elixir",
               ports: ports
             })

    assert :ok = Deployer.Monitor.stop_service(name, sname)
    assert {:ok, %{}} = Deployer.Monitor.state(sname)
    assert :ok = Deployer.Monitor.restart(sname)
    assert {:ok, ["eval x"]} = Deployer.Monitor.run_pre_commands(sname, ["eval x"], :new)
    assert {:ok, ref} = Deployer.Monitor.start_pre_commands(sname, [], :new)
    assert is_reference(ref)
    assert :ok = Deployer.Monitor.cancel_pre_commands(sname, ref)
  end

  @tag :capture_log
  test "Do not change state when an invalid :check_running msg is received", %{
    elixir_name: name,
    elixir_sname: sname,
    ports: ports
  } do
    test_event_ref = make_ref()
    test_pid_process = self()
    os_pid = 123_456

    FixtureFiles.create_bin_files(sname)

    Deployer.StatusMock
    |> stub(:current_version_map, fn ^sname ->
      %Catalog.Version{version: "1.0.0"}
    end)

    Host.CommanderMock
    |> expect(:run_link, fn _command, _options ->
      # Wait a timer greater than min_ready_ms to guarantee app is in the
      # running state
      Process.send_after(test_pid_process, {:handle_ref_event, test_event_ref}, 100)
      {:ok, test_pid_process, os_pid}
    end)
    |> expect(:run, fn _commands, _options ->
      {:ok, test_pid_process}
    end)
    |> stub(:stop, fn ^test_pid_process -> :ok end)

    assert {:ok, pid} =
             MonitorApp.start_service(%Service{
               name: name,
               sname: sname,
               language: "elixir",
               ports: ports,
               readiness: %Readiness{type: :timeout, min_ready_ms: 10}
             })

    assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

    state = MonitorApp.state(sname)

    send(pid, {:check_running, :any, :any})

    :timer.sleep(100)

    assert state == MonitorApp.state(sname)

    assert :ok = MonitorApp.stop_service(name, sname)
  end

  test "list/1" do
    Deployer.MonitorMock
    |> expect(:list, fn _options -> [] end)

    assert [] == Deployer.Monitor.list([])
  end

  test "subscribe_new_deploy/0" do
    Deployer.MonitorMock
    |> expect(:subscribe_new_deploy, fn -> :ok end)

    assert :ok == Deployer.Monitor.subscribe_new_deploy()
  end

  test "init_all_monitor_supervisors/0" do
    with_mock DynamicSupervisor, [:passthrough],
      start_child: fn _module, _spec -> {:ok, self()} end do
      assert :ok == Deployer.Monitor.init_all_monitor_supervisors()
    end
  end

  # Starts a monitor with a running application. `pre_command` answers each pre-command the
  # monitor starts, and runs in the monitor process, as erlexec does
  defp start_running_monitor(%{elixir_name: name, elixir_sname: sname, ports: ports}, pre_command) do
    test_pid = self()
    ref = make_ref()
    FixtureFiles.create_bin_files(sname)

    Deployer.StatusMock
    |> stub(:current_version_map, fn ^sname -> %Catalog.Version{version: "1.0.0"} end)

    Host.CommanderMock
    |> expect(:run_link, fn _command, _options ->
      Process.send_after(test_pid, {:handle_ref_event, ref}, 100)
      {:ok, test_pid, 123_456}
    end)
    |> stub(:run, fn command, options ->
      if :monitor in options do
        send(test_pid, {:pre_command_options, options})
        pre_command.(command)
      else
        {:ok, test_pid}
      end
    end)
    |> stub(:stop, fn _pid -> :ok end)

    assert {:ok, monitor} =
             MonitorApp.start_service(%Service{
               name: name,
               sname: sname,
               language: "elixir",
               ports: ports,
               readiness: %Readiness{type: :timeout, min_ready_ms: 10}
             })

    assert_receive {:handle_ref_event, ^ref}, 1_000
    monitor
  end

  # erlexec reports the end of a monitored command with a DOWN message keyed by the OS pid
  defp exit_pre_command(reason) do
    {exec_pid, os_pid} = {spawn(fn -> :ok end), System.unique_integer([:positive])}
    send(self(), {:DOWN, os_pid, :process, exec_pid, reason})
    {:ok, exec_pid, os_pid}
  end

  # Linked to the monitor that starts it, so it ends with the monitor
  defp running_pre_command do
    exec_pid = spawn_link(fn -> Process.sleep(:infinity) end)
    {:ok, exec_pid, System.unique_integer([:positive])}
  end

  defp wait_for_status(sname, status, attempts \\ 100)
  defp wait_for_status(_sname, _status, 0), do: :timeout

  defp wait_for_status(sname, status, attempts) do
    case MonitorApp.state(sname) do
      %{status: ^status} ->
        :ok

      _state ->
        Process.sleep(10)
        wait_for_status(sname, status, attempts - 1)
    end
  end

  describe "Application secrets" do
    @secret_value "ecto://user:top-secret-password@db/app"

    defp secrets do
      %Foundation.Yaml.Secrets{
        adapter: Foundation.ConfigProvider.SecretsMock,
        path: "vaults/production/items/myelixir"
      }
    end

    defp secrets_service(%{elixir_name: name, elixir_sname: sname, ports: ports}) do
      %Service{
        name: name,
        sname: sname,
        language: "elixir",
        ports: ports,
        secrets: secrets(),
        retry_delay_pre_commands: 10,
        readiness: %Readiness{type: :timeout, min_ready_ms: 10}
      }
    end

    defp env_option(options), do: options |> List.keyfind(:env, 0) |> elem(1)

    @tag :capture_log
    test "the secrets are read at the start and reach the application through its environment",
         context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      Foundation.ConfigProvider.SecretsMock
      |> expect(:application_env, fn "vaults/production/items/myelixir" ->
        {:ok, [{"DATABASE_URL", @secret_value}, {"OP_CONNECT_TOKEN", "the-app-own-token"}]}
      end)

      Host.CommanderMock
      |> expect(:run_link, fn command, options ->
        send(test_pid, {:started, command, options})
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, monitor} = MonitorApp.start_service(secrets_service(context))

      assert_receive {:started, command, options}, 1_000

      env = env_option(options)

      assert {"DATABASE_URL", @secret_value} in env

      # The credentials DeployEx reads 1Password with are removed from the environment the
      # application inherits. One of its own secrets with the same name is set after that
      assert {"OP_CONNECT_HOST", false} in env
      assert {"OP_SERVICE_ACCOUNT_TOKEN", false} in env

      assert Enum.find_index(env, &(&1 == {"OP_CONNECT_TOKEN", false})) <
               Enum.find_index(env, &(&1 == {"OP_CONNECT_TOKEN", "the-app-own-token"}))

      # The values are not in the command, which the process list shows, nor in the state
      # that other processes read
      refute command =~ "top-secret-password"
      refute inspect(MonitorApp.state(context.elixir_sname)) =~ "top-secret-password"

      # They are kept for the next restart in the process dictionary of the monitor, which
      # the process page of the dashboard prints, so not as a term that prints its values
      {:dictionary, dictionary} = Process.info(monitor, :dictionary)
      assert Enum.any?(dictionary, &match?({{MonitorApp, :secret_env}, _kept}, &1))
      refute inspect(dictionary, limit: :infinity) =~ "top-secret-password"

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "an application without secrets is only given the removal of the 1Password credentials",
         context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> expect(:run_link, fn _command, options ->
        send(test_pid, {:started, options})
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, _pid} =
               MonitorApp.start_service(%{secrets_service(context) | secrets: nil})

      assert_receive {:started, options}, 1_000

      assert env_option(options) == [
               {"OP_CONNECT_HOST", false},
               {"OP_CONNECT_TOKEN", false},
               {"OP_SERVICE_ACCOUNT_TOKEN", false},
               {"ERL_CRASH_DUMP", Catalog.crash_dump_path(context.elixir_sname)}
             ]

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    test "an application is not started while its secrets cannot be read", context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      # Refused twice, then readable. The mock runs in the monitor, so it counts there
      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path ->
        attempt = Process.get(:secrets_attempt, 1)
        Process.put(:secrets_attempt, attempt + 1)
        send(test_pid, {:secrets_read, attempt})

        if attempt < 3,
          do: {:error, {:http_status, 401, "/v1/vaults"}},
          else: {:ok, [{"DATABASE_URL", @secret_value}]}
      end)

      Host.CommanderMock
      |> expect(:run_link, 1, fn _command, options ->
        send(test_pid, {:started, options})
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      log =
        capture_log(fn ->
          assert {:ok, _pid} = MonitorApp.start_service(secrets_service(context))

          assert_receive {:secrets_read, 1}, 1_000
          assert_receive {:secrets_read, 2}, 1_000
          refute_received {:started, _options}

          assert_receive {:started, options}, 1_000
          assert {"DATABASE_URL", @secret_value} in env_option(options)

          assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
        end)

      assert log =~ "Could not read the secrets of sname: #{context.elixir_sname}"
      assert log =~ "{:http_status, 401"
      refute log =~ "top-secret-password"
    end

    test "a restart uses the secrets of the last start when they cannot be read again",
         context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path ->
        attempt = Process.get(:secrets_attempt, 1)
        Process.put(:secrets_attempt, attempt + 1)

        if attempt == 1,
          do: {:ok, [{"DATABASE_URL", @secret_value}]},
          else: {:error, {:request_failed, :econnrefused}}
      end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, options ->
        send(test_pid, {:started, options})
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      log =
        capture_log(fn ->
          assert {:ok, monitor} = MonitorApp.start_service(secrets_service(context))
          assert_receive {:started, _options}, 1_000

          # The application went down and the secret store is unreachable right then
          send(monitor, {:run_service, context.elixir_sname})

          assert_receive {:started, options}, 1_000
          assert {"DATABASE_URL", @secret_value} in env_option(options)

          assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
        end)

      assert log =~ "using the ones from its last start"
      refute log =~ "top-secret-password"
    end

    @tag :capture_log
    test "the pre_commands of a deployment get the secrets too", context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname ->
        %Catalog.Version{version: "1.0.0", pre_commands: ["eval Migrate.run"]}
      end)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:ok, [{"DATABASE_URL", @secret_value}]} end)

      Host.CommanderMock
      |> stub(:run, fn command, options ->
        if command =~ "eval Migrate.run", do: send(test_pid, {:pre_command, command, options})
        {:ok, test_pid}
      end)
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started)
        {:ok, test_pid, 123_456}
      end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, _pid} = MonitorApp.start_service(secrets_service(context))

      assert_receive {:pre_command, command, options}, 1_000
      assert {"DATABASE_URL", @secret_value} in env_option(options)
      refute command =~ "top-secret-password"

      assert_receive :started, 1_000

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    # What the node of the application is told, in the order it is told. It is told with
    # functions of Erlang and charlists, which an Erlang or a Gleam node has too. A reply
    # other than :ok is what the call that sets, or the one that removes, answers
    defp stub_node(test_pid, reply \\ :ok, failing \\ :both) do
      Foundation.RpcMock
      |> stub(:call, fn
        _node, :lists, :zipwith, [fun, names, values], _timeout ->
          assert fun == (&:os.putenv/2)
          env = Enum.zip(Enum.map(names, &to_string/1), Enum.map(values, &to_string/1))
          send(test_pid, {:put_env, env})

          if reply == :ok or failing == :unset,
            do: Enum.map(names, fn _name -> true end),
            else: reply

        _node, :lists, :foreach, [fun, names], _timeout ->
          assert fun == (&:os.unsetenv/1)
          Enum.each(names, &send(test_pid, {:delete_env, to_string(&1)}))
          reply
      end)
    end

    defp start_with_secrets(context, env, service \\ %{}) do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:ok, env} end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started)
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      assert {:ok, monitor} =
               context |> secrets_service() |> Map.merge(service) |> MonitorApp.start_service()

      assert_receive :started, 1_000
      monitor
    end

    @tag :capture_log
    test "refresh_secrets/1 gives the running node the secrets as they are now", context do
      test_pid = self()
      start_with_secrets(context, [{"DATABASE_URL", @secret_value}, {"OLD_TOKEN", "old"}])
      stub_node(test_pid)

      # One value changed, one secret is new and one left the secret store
      now = [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}, {"NEW_TOKEN", "new"}]

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:ok, now} end)

      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      assert_received {:put_env, ^now}
      assert_received {:delete_env, "OLD_TOKEN"}
      refute_received {:delete_env, _name}

      # Nothing left since the last refresh, so nothing is removed again
      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      assert_received {:put_env, ^now}
      refute_received {:delete_env, _name}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "refresh_secrets/1 does nothing for an application without secrets", context do
      test_pid = self()
      FixtureFiles.create_bin_files(context.elixir_sname)

      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname -> %Catalog.Version{version: "1.0.0"} end)

      Host.CommanderMock
      |> stub(:run_link, fn _command, _options ->
        send(test_pid, :started)
        {:ok, test_pid, 123_456}
      end)
      |> stub(:run, fn _command, _options -> {:ok, test_pid} end)
      |> stub(:stop, fn _pid -> :ok end)

      # Neither the secret store nor the node is asked anything
      Foundation.RpcMock
      |> stub(:call, fn _node, _module, _function, _args, _timeout ->
        flunk("no rpc call expected")
      end)

      assert {:ok, _pid} = MonitorApp.start_service(%{secrets_service(context) | secrets: nil})
      assert_receive :started, 1_000

      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    test "refresh_secrets/1 keeps what the node has when the secrets cannot be read", context do
      test_pid = self()
      started_with = [{"DATABASE_URL", @secret_value}]
      start_with_secrets(context, started_with)
      stub_node(test_pid)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:error, {:request_failed, :econnrefused}} end)

      log =
        capture_log(fn ->
          assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)
        end)

      # The ones from its start are what it is given again, and nothing is removed
      assert_received {:put_env, ^started_with}
      refute_received {:delete_env, _name}
      assert log =~ "using the ones from its last start"
      refute log =~ "top-secret-password"

      capture_log(fn ->
        assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
      end)
    end

    @tag :capture_log
    test "refresh_secrets/1 returns an error when there are no secrets to give", context do
      test_pid = self()

      # No version is set, so the application never started and nothing was read
      Deployer.StatusMock
      |> stub(:current_version_map, fn _sname ->
        send(test_pid, :no_version)
        %Catalog.Version{}
      end)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:error, {:http_status, 401, "/v1/vaults"}} end)

      assert {:ok, _pid} = MonitorApp.start_service(secrets_service(context))
      assert_receive :no_version, 1_000

      assert MonitorApp.refresh_secrets(context.elixir_sname) ==
               {:error, {:secrets, {:http_status, 401, "/v1/vaults"}}}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "refresh_secrets/1 does not return what a node that could not be updated answered",
         context do
      test_pid = self()
      start_with_secrets(context, [{"DATABASE_URL", @secret_value}, {"OLD_TOKEN", "old"}])

      now = [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}]

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:ok, now} end)

      # The answer of a failed call can hold its arguments
      stub_node(test_pid, {:badrpc, {:EXIT, {:undef, [{System, :put_env, [now], []}]}}})

      assert MonitorApp.refresh_secrets(context.elixir_sname) ==
               {:error, {:secrets, :node_not_updated}}

      # Nothing is removed from a node that could not be given the secrets
      assert_received {:put_env, ^now}
      refute_received {:delete_env, _name}

      # The node still has what it was started with, so the secret that left is removed by
      # the refresh that reaches it
      stub_node(test_pid)

      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      assert_received {:put_env, ^now}
      assert_received {:delete_env, "OLD_TOKEN"}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "refresh_secrets/1 removes at the next refresh what it could not remove", context do
      test_pid = self()
      start_with_secrets(context, [{"DATABASE_URL", @secret_value}, {"OLD_TOKEN", "old"}])

      now = [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}, {"NEW_TOKEN", "new"}]

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path -> {:ok, now} end)

      # The secrets are set, the one that left is not removed
      stub_node(test_pid, {:badrpc, :timeout}, :unset)

      assert MonitorApp.refresh_secrets(context.elixir_sname) ==
               {:error, {:secrets, :node_not_updated}}

      assert_received {:put_env, ^now}
      assert_received {:delete_env, "OLD_TOKEN"}

      # It is still on the node, and so is the new one, which is not taken for one that left
      stub_node(test_pid)

      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      assert_received {:put_env, ^now}
      assert_received {:delete_env, "OLD_TOKEN"}
      refute_received {:delete_env, _name}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "refresh_secrets/1 leaves alone what the YAML of the application sets", context do
      test_pid = self()

      # The run script exports the env and the ports of the YAML after the secrets, so at a
      # start they win over a secret with the same name
      service = %{env: ["API_URL=https://api.internal", "FLAG"]}

      start_with_secrets(
        context,
        [{"DATABASE_URL", @secret_value}, {"API_URL", "from-the-item"}, {"PORT", "9999"}],
        service
      )

      stub_node(test_pid)

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path ->
        {:ok, [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}, {"PATH", "/tmp"}]}
      end)

      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)

      # Neither set nor removed: API_URL and PORT come from the YAML, PATH from the script
      assert_received {:put_env, [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}]}
      refute_received {:delete_env, _name}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    @tag :capture_log
    test "refresh_secrets/2 gives the monitor the time it is told, not that of a default call",
         context do
      test_pid = self()
      start_with_secrets(context, [{"DATABASE_URL", @secret_value}])
      stub_node(test_pid)

      now = [{"DATABASE_URL", "ecto://user:rotated-password@db/app"}]

      Foundation.ConfigProvider.SecretsMock
      |> stub(:application_env, fn _path ->
        Process.sleep(300)
        {:ok, now}
      end)

      # Too little time for this read: the caller is told, it does not take it for done.
      # A default call would have waited and answered :ok
      assert MonitorApp.refresh_secrets(context.elixir_sname, 50) ==
               {:error, {:secrets, :monitor_not_answering}}

      # The time refresh_secrets/1 gives is far more than a secret store takes
      assert :ok = MonitorApp.refresh_secrets(context.elixir_sname)
      assert_received {:put_env, ^now}

      assert :ok = MonitorApp.stop_service(context.elixir_name, context.elixir_sname)
    end

    test "refresh_secrets/1 returns an error for a monitor that does not answer", context do
      assert MonitorApp.refresh_secrets(context.elixir_sname) ==
               {:error, {:secrets, :monitor_not_answering}}
    end
  end
end
