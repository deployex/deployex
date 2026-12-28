defmodule Deployer.EngineTest do
  use ExUnit.Case, async: false

  # Deployment logs its normal progress (hot upgrades, pre-commands, config checks) at
  # warning/error for cases this suite exercises deliberately - expected, but noisy.
  @moduletag :capture_log

  import Mox
  import Mock
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Engine
  alias Deployer.Fixture.Files, as: FixtureFiles
  alias Deployer.Lock
  alias Foundation.Catalog
  alias Foundation.Fixture.Catalog, as: FixtureCatalog

  setup do
    # Every worker subscribes and then reads the list on start up, the tests that care about
    # the ghosted list override these with their own expectations
    stub(Deployer.StatusMock, :subscribe_ghosted_versions, fn name ->
      Phoenix.PubSub.subscribe(Deployer.PubSub, "deployex::ghosted_versions::#{name}")
    end)

    stub(Deployer.StatusMock, :ghosted_version_list, fn _name -> [] end)

    # A worker reads the monitor state of each installed sname on start up. No monitor runs
    # unless a test says so
    stub(Deployer.MonitorMock, :state, fn _sname -> %Deployer.Monitor{} end)

    FixtureCatalog.cleanup()
  end

  describe "init_worker/1" do
    # init_worker/1 is what both init_all_workers/0 (a %{} straight out of config/dev.exs,
    # see the "local-*" guides) and a YamlApplication (already resolved by Foundation.Yaml)
    # go through - this only ever changes something for the former, see Deployer.Engine
    defp init_worker_state(application) do
      Deployer.StatusMock
      |> stub(:list_installed_apps, fn _name -> [] end)

      :ok = Engine.init_worker(application)

      :sys.get_state(String.to_atom(application.name))
    end

    @tag :capture_log
    test "defaults a non-BEAM language with no readiness given to a timeout check" do
      state =
        init_worker_state(%{
          name: "mypythonapp",
          language: "python",
          deploy_rollback_timeout_ms: 60_000,
          deploy_schedule_interval_ms: 60_000
        })

      assert %Foundation.Yaml.Readiness{type: :timeout} = state.readiness
    end

    @tag :capture_log
    test "keeps the otp default for a BEAM language with no readiness given" do
      state =
        init_worker_state(%{
          name: "myelixirapp",
          language: "elixir",
          deploy_rollback_timeout_ms: 60_000,
          deploy_schedule_interval_ms: 60_000
        })

      assert %Foundation.Yaml.Readiness{type: :otp} = state.readiness
    end

    @tag :capture_log
    test "keeps an explicit readiness as given, even for a non-BEAM language" do
      state =
        init_worker_state(%{
          name: "mynodeapp",
          language: "nodejs",
          deploy_rollback_timeout_ms: 60_000,
          deploy_schedule_interval_ms: 60_000,
          readiness: %Foundation.Yaml.Readiness{type: :http, port_key: "PORT", path: "/health"}
        })

      assert %Foundation.Yaml.Readiness{type: :http, port_key: "PORT", path: "/health"} =
               state.readiness
    end

    @tag :capture_log
    test "leaves the otp default alone for a language DeployEx has no adapter for" do
      state =
        init_worker_state(%{
          name: "mybogusapp",
          language: "bogus",
          deploy_rollback_timeout_ms: 60_000,
          deploy_schedule_interval_ms: 60_000
        })

      assert %Foundation.Yaml.Readiness{type: :otp} = state.readiness
    end
  end

  describe "Initialization tests" do
    @tag :capture_log
    test "init/1" do
      name = "myelixir"
      language = "elixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 5_000,
                   name: name,
                   language: language
                 })

        assert {:error, {:already_started, _pid}} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 5_000,
                   name: name,
                   language: language
                 })
      end
    end

    @tag :capture_log
    test "Initialization with version not configured" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> expect(:current_version, 1, fn _sname -> "1.0.0" end)
      |> expect(:update, 0, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 0, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:stop_service, 0, fn _name, _sname -> :ok end)
      |> expect(:start_service, 0, fn _service ->
        {:ok, self()}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        nil
      end)
      |> expect(:download_release, 0, fn _app_name, _version, _download_path -> :ok end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language
                          })

                 assert_receive {:handle_ref_event, ^ref}, 1_000
               end
             end) =~ "No versions set yet for myelixir"
    end

    test "A release that does not verify is reported when it is refused and when the reason changes" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      {public_key, _private_key} = :crypto.generate_key(:eddsa, :ed25519)
      applications = Application.fetch_env!(:foundation, :applications)
      on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)

      Application.put_env(:foundation, :applications, [
        %{name: name, release_public_key: [public_key]} | applications
      ])

      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("release_verification_failed")
      )

      Deployer.StatusMock
      |> stub(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> nil end)
      |> expect(:set_current_version_map, 0, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 0, fn _service -> {:ok, self()} end)

      # The release is read at every check. It has no signature for three of them, then one
      # that is not a signature: two reasons, each reported at its second check in a row.
      Deployer.ReleaseMock
      |> stub(:download_current_json, fn ^name -> ~s({"version": "1.0.0"}) end)
      |> stub(:download_current_json_signature, fn ^name ->
        called = Process.get("download_current_json_signature", 0)
        Process.put("download_current_json_signature", called + 1)

        if called == 6, do: send(pid, {:handle_ref_event, ref})
        if called < 3, do: nil, else: "not a signature"
      end)
      |> expect(:download_release, 0, fn _app_name, _version, _download_path -> :ok end)

      log =
        capture_log(fn ->
          assert {:ok, _pid} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 1_000,
                     deploy_schedule_interval_ms: 50,
                     name: name,
                     language: language
                   })

          assert_receive {:handle_ref_event, ^ref}, 2_000
        end)

      assert_received {"release_verification_failed",
                       %{name: ^name, reason: :signature_not_found, message: not_signed}}

      assert not_signed =~ "current.json.sig could not be read"

      assert_received {"release_verification_failed",
                       %{name: ^name, reason: :signature_malformed, node: node}}

      assert node == node()
      refute_received {"release_verification_failed", _payload}

      assert length(String.split(log, "The release of myelixir was refused: ")) == 3
    end

    test "A release refused at one check and not at the next is not reported" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      {public_key, _private_key} = :crypto.generate_key(:eddsa, :ed25519)
      applications = Application.fetch_env!(:foundation, :applications)
      on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)

      Application.put_env(:foundation, :applications, [
        %{name: name, release_public_key: [public_key]} | applications
      ])

      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("release_verification_failed")
      )

      Deployer.StatusMock
      |> stub(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> nil end)
      |> expect(:set_current_version_map, 0, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 0, fn _service -> {:ok, self()} end)

      # What a check that falls between two uploads reads: never the same refusal twice
      # in a row
      Deployer.ReleaseMock
      |> stub(:download_current_json, fn ^name -> ~s({"version": "1.0.0"}) end)
      |> stub(:download_current_json_signature, fn ^name ->
        called = Process.get("download_current_json_signature", 0)
        Process.put("download_current_json_signature", called + 1)

        if called == 6, do: send(pid, {:handle_ref_event, ref})
        if rem(called, 2) == 0, do: nil, else: "not a signature"
      end)
      |> expect(:download_release, 0, fn _app_name, _version, _download_path -> :ok end)

      log =
        capture_log(fn ->
          assert {:ok, _pid} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 1_000,
                     deploy_schedule_interval_ms: 50,
                     name: name,
                     language: language
                   })

          assert_receive {:handle_ref_event, ^ref}, 2_000
        end)

      refute_received {"release_verification_failed", _payload}
      refute log =~ "was refused"
    end

    @tag :capture_log
    test "Initialization with version configured" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(sname)
      version = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> expect(:current_version, 2, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname}]
      end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^sname} ->
        send(pid, {:handle_ref_event, ref})
        {:ok, self()}
      end)

      Deployer.ReleaseMock
      |> expect(:download_version_map, 0, fn _app_name -> nil end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end
    end

    # An operator can remove the ghost from the dashboard before the version deploys again
    for {label, ghosted} <- [{"ghosted", ["2.0.0"]}, {"no longer ghosted", []}] do
      @tag :capture_log
      test "Initialization keeps the app when a rolled back version tops the history - #{label}" do
        name = "myelixir"
        language = "elixir"

        ref = make_ref()
        pid = self()
        sname = Catalog.create_sname("myelixir")
        FixtureFiles.create_bin_files(sname)

        Deployer.StatusMock
        |> expect(:ghosted_version_list, fn _name ->
          Enum.map(unquote(ghosted), &%Catalog.Version{version: &1, name: name})
        end)
        |> expect(:list_installed_apps, fn _name -> [sname] end)
        |> expect(:current_version, 2, fn _sname -> "1.0.0" end)
        |> expect(:history_version_list, fn _name, _options ->
          [
            %Catalog.Version{version: "2.0.0", sname: "myelixir-rolledback"},
            %Catalog.Version{version: "1.0.0", sname: sname}
          ]
        end)

        Deployer.MonitorMock
        |> expect(:start_service, 1, fn %{sname: ^sname} ->
          send(pid, {:handle_ref_event, ref})
          {:ok, self()}
        end)

        Deployer.ReleaseMock
        |> expect(:download_version_map, 0, fn _app_name -> nil end)

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, _pid} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 1_000,
                     deploy_schedule_interval_ms: 100,
                     name: name,
                     language: language
                   })

          assert_receive {:handle_ref_event, ^ref}, 1_000
        end

        assert File.exists?(Catalog.bin_path(sname, :current))
      end
    end

    @tag :capture_log
    test "Initialization keeps the app that runs a version ghosted on another replica" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      upgraded_sname = Catalog.create_sname("myelixir")
      other_sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(upgraded_sname)
      FixtureFiles.create_bin_files(other_sname)

      Deployer.StatusMock
      |> expect(:ghosted_version_list, fn _name ->
        [%Catalog.Version{version: "2.0.0", name: name}]
      end)
      |> expect(:list_installed_apps, fn _name -> [upgraded_sname, other_sname] end)
      |> stub(:current_version, fn
        ^upgraded_sname -> "2.0.0"
        _sname -> "1.0.0"
      end)
      |> expect(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: upgraded_sname},
          %Catalog.Version{version: "1.0.0", sname: other_sname}
        ]
      end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^upgraded_sname} ->
        send(pid, {:handle_ref_event, ref})
        {:ok, self()}
      end)

      Deployer.ReleaseMock
      |> expect(:download_version_map, 0, fn _app_name -> nil end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end

      refute File.exists?(Catalog.bin_path(other_sname, :current))
    end
  end

  describe "Engine worker restart resilience" do
    @tag :capture_log
    test "Initialization tolerates an already running monitor service" do
      # Monitors live in a separate supervision tree, so when the engine
      # worker is restarted by its supervisor the monitor for the installed
      # application may still be running
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(sname)
      version = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname}]
      end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^sname} ->
        send(pid, {:handle_ref_event, ref})
        {:error, {:already_started, self()}}
      end)
      |> stub(:state, fn ^sname ->
        %Deployer.Monitor{sname: sname, current_pid: self(), status: :running}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version, hash: "local", pre_commands: []}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        # Let the engine run a few schedule cycles after initialization
        :timer.sleep(300)

        assert Process.alive?(worker_pid)

        state = :sys.get_state(String.to_atom(name))
        assert %Deployer.Engine.Deployment{sname: ^sname, state: :active} = state.deployments[1]
      end
    end

    @tag :capture_log
    test "Application running notification before the rollback timer is armed" do
      # A monitor that survived an engine worker restart can report the
      # application running before the engine arms any rollback timer
      name = "myelixir"
      language = "elixir"

      sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(sname)
      version = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname}]
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 60_000,
                   name: name,
                   language: language
                 })

        # No schedule cycle has run yet, so no rollback timer is armed
        Engine.notify_application_running(sname)

        state = :sys.get_state(String.to_atom(name))

        assert Process.alive?(worker_pid)
        assert state.current == 1
      end
    end

    # A hot upgrade's pre-commands show :pre_commands while the app keeps running
    for status <- [:running, :pre_commands] do
      @tag :capture_log
      test "A restart does not stop an app its monitor already runs after the rollback timeout - #{status}" do
        name = "myelixir"
        test_pid = self()
        sname = Catalog.create_sname(name)
        FixtureFiles.create_bin_files(sname)
        version = "1.2.3"

        Deployer.StatusMock
        |> expect(:list_installed_apps, fn _name -> [sname] end)
        |> stub(:current_version, fn _sname -> version end)
        |> expect(:history_version_list, fn _name, _options ->
          [%Catalog.Version{version: version, sname: sname}]
        end)
        |> stub(:add_ghosted_version, fn version_map ->
          send(test_pid, {:ghosted, version_map})
          {:ok, [version_map]}
        end)
        |> stub(:current_version_map, fn _sname ->
          %{version: version, hash: "local", pre_commands: []}
        end)

        Deployer.MonitorMock
        |> expect(:start_service, 1, fn %{sname: ^sname} ->
          {:error, {:already_started, self()}}
        end)
        |> stub(:state, fn ^sname ->
          %Deployer.Monitor{sname: sname, current_pid: self(), status: unquote(status)}
        end)
        |> stub(:stop_service, fn _name, sname ->
          send(test_pid, {:stopped, sname})
          :ok
        end)

        Deployer.ReleaseMock
        |> stub(:download_version_map, fn _app_name ->
          %{version: version, hash: "local", pre_commands: []}
        end)

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, worker_pid} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 100,
                     deploy_schedule_interval_ms: 50,
                     name: name,
                     language: "elixir"
                   })

          # Several rollback timeouts pass, the monitor never reports the app running again
          refute_receive {:stopped, _sname}, 500
          refute_received {:ghosted, _version_map}

          assert Process.alive?(worker_pid)

          assert %{current: 1, deployments: %{1 => deployment}} = :sys.get_state(worker_pid)
          assert %Engine.Deployment{sname: ^sname, state: :active, timer_ref: nil} = deployment
        end
      end
    end

    @tag :capture_log
    test "A restart with every replica already running initializes each one without a window" do
      name = "myelixir"
      test_pid = self()
      sname_1 = Catalog.create_sname(name)
      sname_2 = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(sname_1)
      FixtureFiles.create_bin_files(sname_2)
      version = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname_1, sname_2] end)
      |> stub(:current_version, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname_1}]
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:start_service, sname})
        {:error, {:already_started, self()}}
      end)
      |> stub(:state, fn sname ->
        %Deployer.Monitor{sname: sname, current_pid: self(), status: :running}
      end)
      |> expect(:stop_service, 0, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version, hash: "local", pre_commands: []}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 100,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:start_service, ^sname_1}, 1_000
        assert_receive {:start_service, ^sname_2}, 1_000

        # Past the rollback timeout of both instances
        Process.sleep(300)

        assert %{current: 1, deployments: deployments} = :sys.get_state(worker_pid)

        assert %Engine.Deployment{sname: ^sname_1, state: :active, timer_ref: nil} =
                 deployments[1]

        assert %Engine.Deployment{sname: ^sname_2, state: :active, timer_ref: nil} =
                 deployments[2]
      end
    end

    @tag :capture_log
    test "A restart keeps the ports a running app holds out of the next full deployment" do
      name = "myelixir"
      test_pid = self()
      sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(sname)

      # The first full deployment moved instance 1 to the spare set, base + replicas
      running_ports = [%{key: "PORT", base: 4001}]

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: "1.0.0", sname: sname}]
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> stub(:start_service, fn
        %{sname: ^sname, readiness: %Foundation.Yaml.Readiness{type: :otp}} ->
          {:error, {:already_started, self()}}

        %{sname: new_sname, ports: ports, readiness: %Foundation.Yaml.Readiness{type: :otp}} ->
          send(test_pid, {:full_deployment, new_sname, ports})
          {:ok, self()}
      end)
      |> stub(:state, fn
        ^sname ->
          %Deployer.Monitor{
            sname: sname,
            current_pid: self(),
            status: :running,
            ports: running_ports
          }

        _sname ->
          %Deployer.Monitor{}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0,
          do: %{version: "2.0.0", hash: "local", pre_commands: []},
          else: %{version: "1.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir",
                   readiness: %Foundation.Yaml.Readiness{type: :otp}
                 })

        assert_receive {:full_deployment, _new_sname, [%{key: "PORT", base: 4000}]}, 1_000
      end
    end

    test "A restart gives the other instances and the spare set only the ports nobody holds" do
      name = "myelixir"
      sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(sname)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: "1.0.0", sname: sname}]
      end)

      Deployer.MonitorMock
      |> stub(:state, fn ^sname ->
        %Deployer.Monitor{sname: sname, ports: [%{key: "PORT", base: 4001}]}
      end)

      assert {:ok, worker_pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 replicas: 2,
                 replica_ports: [%{key: "PORT", base: 4000}],
                 deploy_rollback_timeout_ms: 60_000,
                 # no scheduled check lands during the test
                 deploy_schedule_interval_ms: 60_000,
                 name: name,
                 language: "elixir"
               })

      assert %{deployments: deployments, available_ports: [%{key: "PORT", base: 4002}]} =
               :sys.get_state(worker_pid)

      assert %Engine.Deployment{sname: ^sname, ports: [%{key: "PORT", base: 4001}]} =
               deployments[1]

      assert %Engine.Deployment{sname: nil, ports: [%{key: "PORT", base: 4000}]} = deployments[2]
    end

    # Start up pre-commands run before the monitor has a current pid
    for {status, pid?} <- [starting: true, pre_commands: false] do
      @tag :capture_log
      test "A restart while the monitor still starts the app keeps the rollback window - #{status}" do
        name = "myelixir"
        sname = Catalog.create_sname(name)
        FixtureFiles.create_bin_files(sname)
        version = "1.2.3"

        Deployer.StatusMock
        |> expect(:list_installed_apps, fn _name -> [sname] end)
        |> stub(:current_version, fn _sname -> version end)
        |> expect(:history_version_list, fn _name, _options ->
          [%Catalog.Version{version: version, sname: sname}]
        end)

        Deployer.MonitorMock
        |> expect(:start_service, 1, fn %{sname: ^sname} ->
          {:error, {:already_started, self()}}
        end)
        |> stub(:state, fn ^sname ->
          current_pid = if unquote(pid?), do: self()
          %Deployer.Monitor{sname: sname, current_pid: current_pid, status: unquote(status)}
        end)

        Deployer.ReleaseMock
        |> stub(:download_version_map, fn _app_name ->
          %{version: version, hash: "local", pre_commands: []}
        end)

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, worker_pid} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 60_000,
                     deploy_schedule_interval_ms: 50,
                     name: name,
                     language: "elixir"
                   })

          Process.sleep(200)

          # The monitor reports the app running once it starts, which closes the window
          assert %{deployments: %{1 => deployment}} = :sys.get_state(worker_pid)
          assert %Engine.Deployment{state: :active, deploying?: true} = deployment
          assert is_reference(deployment.timer_ref)
        end
      end
    end
  end

  describe "Restart during a rollback window" do
    # A full deployment of 2.0.0 is in its rollback window: the new sname tops the history and
    # the previous sname still runs 1.0.0
    defp setup_open_window(name) do
      previous_sname = Catalog.create_sname(name)
      new_sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(previous_sname)
      FixtureFiles.create_bin_files(new_sname)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [previous_sname, new_sname] end)
      |> stub(:current_version, fn
        ^new_sname -> "2.0.0"
        _sname -> "1.0.0"
      end)
      |> expect(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: new_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: previous_sname, deployment: :full_deployment}
        ]
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)

      {previous_sname, new_sname}
    end

    @tag :capture_log
    test "The previous version runs during the window and stays when the new version fails" do
      name = "myelixir"
      test_pid = self()
      {previous_sname, new_sname} = setup_open_window(name)

      Deployer.StatusMock
      |> expect(:current_version_map, fn ^new_sname ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname, ports: ports} ->
        send(test_pid, {:started, sname, ports})
        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, ^new_sname ->
        send(test_pid, {:stopped, new_sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 200,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^previous_sname, [%{key: "PORT", base: 4001}]}, 1_000
        assert_receive {:started, ^new_sname, [%{key: "PORT", base: 4000}]}, 1_000

        assert %{deployment_to_terminate: %{sname: ^previous_sname}, available_ports: []} =
                 :sys.get_state(worker_pid)

        assert_receive {:stopped, ^new_sname}, 1_000

        assert %{deployments: %{1 => deployment}, deployment_to_terminate: nil} =
                 :sys.get_state(worker_pid)

        assert %Engine.Deployment{sname: ^previous_sname, state: :active} = deployment
        assert File.exists?(Catalog.bin_path(previous_sname, :current))
      end
    end

    @tag :capture_log
    test "The previous version stops when the new version runs" do
      name = "myelixir"
      test_pid = self()
      {previous_sname, new_sname} = setup_open_window(name)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, ^previous_sname ->
        send(test_pid, {:stopped, previous_sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000

        Engine.notify_application_running(new_sname)

        assert_receive {:stopped, ^previous_sname}, 1_000
        assert %{deployment_to_terminate: nil} = :sys.get_state(worker_pid)
        refute File.exists?(Catalog.bin_path(previous_sname, :current))
      end
    end

    @tag :capture_log
    test "An engine worker restart stops the previous version when the new one already runs" do
      name = "myelixir"
      test_pid = self()
      {previous_sname, new_sname} = setup_open_window(name)

      # In a window the new sname runs on the spare set and the previous one on the instance set
      Deployer.MonitorMock
      |> stub(:start_service, fn _service -> {:error, {:already_started, self()}} end)
      |> stub(:state, fn
        ^new_sname ->
          %Deployer.Monitor{
            sname: new_sname,
            current_pid: self(),
            status: :running,
            ports: [%{key: "PORT", base: 4001}]
          }

        ^previous_sname ->
          %Deployer.Monitor{sname: previous_sname, ports: [%{key: "PORT", base: 4000}]}
      end)
      |> expect(:stop_service, fn _name, ^previous_sname ->
        send(test_pid, {:stopped, previous_sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:stopped, ^previous_sname}, 1_000

        assert %{
                 deployments: %{1 => deployment},
                 deployment_to_terminate: nil,
                 available_ports: [%{key: "PORT", base: 4000}]
               } = :sys.get_state(worker_pid)

        assert %Engine.Deployment{
                 sname: ^new_sname,
                 ports: [%{key: "PORT", base: 4001}],
                 timer_ref: nil
               } = deployment

        refute File.exists?(Catalog.bin_path(previous_sname, :current))
      end
    end

    # Two replicas: the window runs on instance 1 and instance 2 has not left 1.1.0 yet. Both got
    # 1.1.0 by a hot upgrade, so their snames show twice in the history. A failed download left a
    # sname with no history, and an older sname is one more than fits
    defp setup_open_window_two_replicas(name) do
      [leftover_sname, oldest_sname, other_sname, previous_sname, new_sname] =
        for _ <- 1..5, do: Catalog.create_sname(name)

      Enum.each(
        [leftover_sname, oldest_sname, other_sname, previous_sname, new_sname],
        &FixtureFiles.create_bin_files/1
      )

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name ->
        [leftover_sname, oldest_sname, other_sname, previous_sname, new_sname]
      end)
      |> stub(:current_version, fn
        ^new_sname -> "2.0.0"
        _sname -> "1.0.0"
      end)
      |> stub(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: new_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.1.0", sname: previous_sname, deployment: :hot_upgrade},
          %Catalog.Version{version: "1.1.0", sname: other_sname, deployment: :hot_upgrade},
          %Catalog.Version{version: "1.0.0", sname: previous_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: other_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: oldest_sname, deployment: :full_deployment}
        ]
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)

      {other_sname, previous_sname, new_sname, [leftover_sname, oldest_sname]}
    end

    @tag :capture_log
    test "With two replicas, the other replica starts on its version when the window fails" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, removed} = setup_open_window_two_replicas(name)

      Deployer.StatusMock
      |> expect(:current_version_map, fn ^new_sname ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 3, fn %{sname: sname, ports: ports} ->
        send(test_pid, {:started, sname, ports})
        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, ^new_sname ->
        send(test_pid, {:stopped, new_sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 200,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^previous_sname, [%{key: "PORT", base: 4002}]}, 1_000
        assert_receive {:started, ^new_sname, [%{key: "PORT", base: 4000}]}, 1_000

        # It stays stopped in the window, so no running report of it moves the rollout on
        refute_received {:started, ^other_sname, _ports}

        assert_receive {:stopped, ^new_sname}, 1_000
        assert_receive {:started, ^other_sname, [%{key: "PORT", base: 4001}]}, 1_000

        assert %{deployments: %{1 => first, 2 => second}, current: 1} = :sys.get_state(worker_pid)
        assert %Engine.Deployment{sname: ^previous_sname, state: :active} = first
        assert %Engine.Deployment{sname: ^other_sname, state: :active} = second
        assert File.exists?(Catalog.bin_path(other_sname, :current))
        refute Enum.any?(removed, &File.exists?(Catalog.bin_path(&1, :current)))
      end
    end

    @tag :capture_log
    test "With two replicas, the rollout moves on to the other replica when the new version runs" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, _removed} = setup_open_window_two_replicas(name)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, ^previous_sname ->
        send(test_pid, {:stopped, previous_sname})
        :ok
      end)

      # The upgrade of instance 2 starts with the download, which stops it here
      Deployer.ReleaseMock
      |> stub(:download_release, fn _name, version, _path ->
        send(test_pid, {:download, version})
        {:error, :test}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000

        Engine.notify_application_running(new_sname)

        assert_receive {:stopped, ^previous_sname}, 1_000
        assert_receive {:download, "2.0.0"}, 1_000

        assert %{current: 2, deployments: %{2 => %Engine.Deployment{sname: ^other_sname}}} =
                 :sys.get_state(worker_pid)

        refute_received {:started, ^other_sname}
      end
    end

    @tag :capture_log
    test "With two replicas, a replica already on the new version runs through the window" do
      name = "myelixir"
      test_pid = self()
      [upgraded_sname, previous_sname, new_sname] = for _ <- 1..3, do: Catalog.create_sname(name)
      Enum.each([upgraded_sname, previous_sname, new_sname], &FixtureFiles.create_bin_files/1)

      # Instance 1 passed its window on 2.0.0, and the restart came in the window of instance 2
      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [upgraded_sname, previous_sname, new_sname] end)
      |> stub(:current_version, fn
        ^previous_sname -> "1.0.0"
        _sname -> "2.0.0"
      end)
      |> expect(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: new_sname, deployment: :full_deployment},
          %Catalog.Version{version: "2.0.0", sname: upgraded_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: previous_sname, deployment: :full_deployment}
        ]
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname, ports: ports} ->
        send(test_pid, {:started, sname, ports})
        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, ^previous_sname ->
        send(test_pid, {:stopped, previous_sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^previous_sname, [%{key: "PORT", base: 4002}]}, 1_000
        assert_receive {:started, ^upgraded_sname, [%{key: "PORT", base: 4001}]}, 1_000
        assert_receive {:started, ^new_sname, [%{key: "PORT", base: 4000}]}, 1_000

        Engine.notify_application_running(new_sname)

        assert_receive {:stopped, ^previous_sname}, 1_000

        assert %{current: 2, deployments: %{2 => %Engine.Deployment{sname: ^upgraded_sname}}} =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "With two replicas, a stopped replica starts again when its own window fails" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, removed} = setup_open_window_two_replicas(name)
      old_snames = [other_sname, previous_sname | removed]

      # Every sname deployed from here runs 2.0.0
      Deployer.StatusMock
      |> stub(:current_version, fn sname ->
        if sname in old_snames, do: "1.0.0", else: "2.0.0"
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> stub(:current_version_map, fn sname ->
        %{version: Deployer.Status.current_version(sname), hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(test_pid, {:stopped, sname})
        :ok
      end)

      # Instance 2 deploys 2.0.0 fully over its stopped sname, and that window fails
      Deployer.ReleaseMock
      |> stub(:download_release, fn _name, _version, _path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 500,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000
        Engine.notify_application_running(new_sname)
        assert_receive {:stopped, ^previous_sname}, 1_000

        # The new sname of instance 2 never reports running, so its window fails
        refute_received {:started, ^other_sname}
        assert_receive {:started, ^other_sname}, 2_000
      end
    end

    # The version map can change while the worker runs
    defp switchable_version_map(version) do
      table = :ets.new(:version_map, [:public])
      :ets.insert(table, {:version, version})

      stub(Deployer.ReleaseMock, :download_version_map, fn _app_name ->
        [{:version, version}] = :ets.lookup(table, :version)
        %{version: version, hash: "local", pre_commands: []}
      end)

      &:ets.insert(table, {:version, &1})
    end

    # The next sname started, skipping the ones given
    defp receive_started(skip) do
      receive do
        {:started, sname} -> if sname in skip, do: receive_started(skip), else: sname
      after
        1_000 -> flunk("no sname started")
      end
    end

    defp stub_full_deployments do
      Deployer.StatusMock
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_release, fn _name, _version, _path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)
    end

    @tag :capture_log
    test "With two replicas, a stopped replica starts when current.json goes back to its version" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, _removed} = setup_open_window_two_replicas(name)
      set_version = switchable_version_map("2.0.0")
      stub_full_deployments()

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000

        # The pipeline rolls current.json back to 1.0.0 while the window is open
        set_version.("1.0.0")
        rollback_sname = receive_started([previous_sname])
        refute rollback_sname == other_sname
        Engine.notify_application_running(rollback_sname)

        assert_receive {:started, ^other_sname}, 1_000
      end
    end

    @tag :capture_log
    test "With two replicas, a hot upgrade of a stopped replica deploys fully" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, _removed} = setup_open_window_two_replicas(name)
      stub_full_deployments()

      Deployer.HotUpgradeMock
      |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run()"]}
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _pre_commands, _type -> {:ok, make_ref()} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000
        Engine.notify_application_running(new_sname)

        upgrade_sname = receive_started([previous_sname])
        refute upgrade_sname == other_sname

        assert %{current: 2, deployment_to_terminate: %{sname: ^other_sname, state: :stopped}} =
                 :sys.get_state(worker_pid)

        refute_received {:started, ^other_sname}
      end
    end

    @tag :capture_log
    test "With three replicas, an empty instance is deployed before an upgraded one" do
      name = "myelixir"
      test_pid = self()
      [upgraded_sname, previous_sname, new_sname] = for _ <- 1..3, do: Catalog.create_sname(name)
      Enum.each([upgraded_sname, previous_sname, new_sname], &FixtureFiles.create_bin_files/1)

      # The restart came after the window of instance 2 passed, before instance 3 started its own
      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [upgraded_sname, previous_sname, new_sname] end)
      |> stub(:current_version, fn
        ^previous_sname -> "1.0.0"
        _sname -> "2.0.0"
      end)
      |> expect(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: new_sname, deployment: :full_deployment},
          %Catalog.Version{version: "2.0.0", sname: upgraded_sname, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: previous_sname, deployment: :full_deployment}
        ]
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _name, version, _path ->
        send(test_pid, {:download, version})
        {:error, :test}
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 3,
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000
        Engine.notify_application_running(new_sname)

        assert_receive {:download, "2.0.0"}, 1_000
        assert %{current: 2, deployments: %{2 => %{sname: nil}}} = :sys.get_state(worker_pid)
      end
    end

    # The download fails until the returned function lets it through
    defp blocked_download do
      table = :ets.new(:download, [:public])

      stub(Deployer.ReleaseMock, :download_release, fn _name, _version, _path ->
        if :ets.member(table, :open), do: :ok, else: {:error, :test}
      end)

      fn -> :ets.insert(table, {:open}) end
    end

    # The rollout waits on the stopped sname of instance 2, as its download fails
    defp start_rollout_on_stopped_replica(replicas) do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, removed} = setup_open_window_two_replicas(name)
      old_snames = [other_sname, previous_sname | removed]

      Deployer.StatusMock
      |> stub(:current_version, fn sname ->
        if sname in old_snames, do: "1.0.0", else: "2.0.0"
      end)

      stub_full_deployments()
      open_download = blocked_download()

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(test_pid, {:stopped, sname})
        :ok
      end)

      assert {:ok, worker_pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 replicas: replicas,
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 50,
                 name: name,
                 language: "elixir"
               })

      assert_receive {:started, ^new_sname}, 1_000
      Engine.notify_application_running(new_sname)
      assert_receive {:stopped, ^previous_sname}, 1_000

      assert %{current: 2, deployments: %{2 => %{sname: ^other_sname, state: :stopped}}} =
               :sys.get_state(worker_pid)

      %{
        worker_pid: worker_pid,
        open_download: open_download,
        other_sname: other_sname,
        previous_sname: previous_sname,
        removed: removed
      }
    end

    @tag :capture_log
    test "With three replicas, removing one mid-rollout goes back to the stopped replica" do
      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        %{worker_pid: worker_pid, other_sname: other_sname, removed: [_leftover, oldest_sname]} =
          rollout = start_rollout_on_stopped_replica(3)

        # The rollout stays on the stopped replica of instance 2
        Engine.Worker.updated_state_values("myelixir", %{replicas: 2})
        :sys.get_state(worker_pid)
        rollout.open_download.()

        upgrade_sname = receive_started([rollout.previous_sname])
        refute upgrade_sname == other_sname

        assert %{current: 2, deployment_to_terminate: %{sname: ^other_sname, state: :stopped}} =
                 :sys.get_state(worker_pid)

        # The removed instance was stopped, so it has no monitor to stop
        refute_received {:stopped, ^oldest_sname}
      end
    end

    @tag :capture_log
    test "With two replicas, adding one mid-rollout stays on the stopped replica" do
      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        %{worker_pid: worker_pid, other_sname: other_sname} =
          rollout = start_rollout_on_stopped_replica(2)

        # The rollout stays on instance 2 and reaches the new instance after it
        Engine.Worker.updated_state_values("myelixir", %{replicas: 3})
        assert %{current: 2} = :sys.get_state(worker_pid)
        rollout.open_download.()

        upgrade_sname = receive_started([rollout.previous_sname])
        refute upgrade_sname == other_sname

        assert %{current: 2, deployment_to_terminate: %{sname: ^other_sname, state: :stopped}} =
                 :sys.get_state(worker_pid)

        Engine.notify_application_running(upgrade_sname)
        added_sname = receive_started([])

        assert %{current: 3, deployments: %{3 => %{sname: ^added_sname}}} =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    @tag :slow
    test "With two replicas, a hot upgrade in the window keeps the rollout on its instance" do
      name = "myelixir"
      test_pid = self()
      {other_sname, previous_sname, new_sname, removed} = setup_open_window_two_replicas(name)
      old_snames = [other_sname, previous_sname | removed]
      versions = :ets.new(:versions, [:public])
      :ets.insert(versions, {new_sname, "2.0.0"})
      set_version = switchable_version_map("2.0.0")
      stub_full_deployments()

      Deployer.StatusMock
      |> stub(:current_version, fn sname ->
        case :ets.lookup(versions, sname) do
          [{_sname, version}] -> version
          [] -> if sname in old_snames, do: "1.0.0", else: "2.0.1"
        end
      end)
      |> stub(:set_current_version_map, fn sname, release, _attrs ->
        :ets.insert(versions, {sname, release.version})
        :ok
      end)
      |> stub(:current_version_map, fn sname ->
        %{version: Deployer.Status.current_version(sname), hash: "local", pre_commands: []}
      end)
      |> stub(:add_ghosted_version, fn version_map ->
        send(test_pid, {:ghosted, version_map.version})
        {:ok, [version_map]}
      end)

      Deployer.HotUpgradeMock
      |> stub(:check, fn check ->
        deploy = if check.sname == new_sname, do: :hot_upgrade, else: :full_deployment
        {:ok, %{check | deploy: deploy}}
      end)
      |> stub(:execute, fn _execute ->
        # The download and the relup take longer than one schedule tick
        Process.sleep(200)
        :ok
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        send(test_pid, {:started, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(test_pid, {:stopped, sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^new_sname}, 1_000

        # The pipeline publishes 2.0.1, a hot upgrade of 2.0.0, while the window is open
        set_version.("2.0.1")

        upgrade_sname = receive_started([previous_sname])
        Engine.notify_application_running(upgrade_sname)

        refute_receive {:ghosted, _version}, 1_500
      end
    end

    @tag :capture_log
    test "After an engine worker restart, a running replica on the previous version is active" do
      name = "myelixir"
      {other_sname, previous_sname, new_sname, _removed} = setup_open_window_two_replicas(name)

      # Every monitor outlived the engine worker
      Deployer.MonitorMock
      |> stub(:start_service, fn _service -> {:error, {:already_started, self()}} end)
      |> stub(:state, fn sname ->
        ports = %{new_sname => 4001, previous_sname => 4000, other_sname => 4002}

        case ports do
          %{^sname => base} ->
            %Deployer.Monitor{sname: sname, ports: [%{key: "PORT", base: base}]}

          _ports ->
            %Deployer.Monitor{}
        end
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   replicas: 2,
                   replica_ports: [%{key: "PORT", base: 4000}],
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 60_000,
                   name: name,
                   language: "elixir"
                 })

        assert %{deployments: %{2 => %Engine.Deployment{sname: ^other_sname, state: :active}}} =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "No fallback is kept when the newest entry is a rolled back window" do
      name = "myelixir"
      test_pid = self()
      upgraded_sname = Catalog.create_sname(name)
      previous_sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(upgraded_sname)
      FixtureFiles.create_bin_files(previous_sname)

      # The history shows 2.0.0 on one replica and a failed window on another, whose sname is gone
      Deployer.StatusMock
      |> expect(:ghosted_version_list, fn _name -> [%Catalog.Version{version: "2.0.0"}] end)
      |> expect(:list_installed_apps, fn _name -> [upgraded_sname, previous_sname] end)
      |> stub(:current_version, fn
        ^upgraded_sname -> "2.0.0"
        _sname -> "1.0.0"
      end)
      |> expect(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "2.0.0", sname: "myelixir-rolledback"},
          %Catalog.Version{version: "2.0.0", sname: upgraded_sname},
          %Catalog.Version{version: "1.0.0", sname: previous_sname}
        ]
      end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^upgraded_sname} ->
        send(test_pid, {:started, upgraded_sname})
        {:ok, self()}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, ^upgraded_sname}, 1_000
        assert %{deployment_to_terminate: nil} = :sys.get_state(worker_pid)
        refute File.exists?(Catalog.bin_path(previous_sname, :current))
      end
    end
  end

  describe "Checking deployment" do
    @tag :capture_log
    test "Check for new version - full deployment - no pre-commands" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 1 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> expect(:download_version_map, 2, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end
    end

    @tag :capture_log
    test "A release that can never be downloaded does not leak an instance directory on every retry" do
      name = "myelixir"
      language = "elixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> nil end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> {:error, :corrupt} end)

      assert {:ok, _pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 1_000,
                 deploy_schedule_interval_ms: 30,
                 name: name,
                 language: language
               })

      # A handful of scheduled ticks against a release that never installs. Each tick's own
      # instance directory is cleaned up synchronously right after it, so this settles back to
      # empty quickly - sampling it once could land mid-tick and see one in flight. Without the
      # fix every tick only ever adds one, so this would keep growing and never settle
      settle = fn settle, attempt ->
        case File.ls(Catalog.service_path(name)) do
          {:ok, []} ->
            :ok

          {:error, :enoent} ->
            :ok

          _not_empty when attempt < 20 ->
            Process.sleep(25)
            settle.(settle, attempt + 1)

          not_empty ->
            not_empty
        end
      end

      assert settle.(settle, 0) == :ok
    end

    @tag :capture_log
    test "A new version waits for the deployment lock, and holds it while it deploys" do
      name = "myelixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      # Another DeployEx is deploying the application
      holder =
        spawn(fn ->
          :ok = Deployer.Lock.acquire(name, %{to_version: to_version, hold_ms: 60_000})
          send(pid, :lock_taken)

          receive do
            :release -> Deployer.Lock.release(name)
          end
        end)

      assert_receive :lock_taken

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      # The version of the instance is the new one once the deployment has started it
      |> stub(:current_version, fn _sname ->
        if Process.get("start_service", 0) > 1, do: to_version, else: from_version
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> stub(:start_service, fn _service ->
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)
        if called > 0, do: send(pid, {:handle_ref_event, ref})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)
        version = if called > 0, do: to_version, else: from_version
        %{version: version, hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 5_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        # It asks every tick, and does not deploy
        refute_receive {:handle_ref_event, ^ref}, 500

        assert [%{state: :waiting, owner: ^worker, to_version: ^to_version}] =
                 Enum.filter(Deployer.Lock.list(), &(&1.name == name and &1.owner == worker))

        send(holder, :release)
        assert_receive {:handle_ref_event, ^ref}, 1_000

        # The window is open, so the lock is held by the worker
        :sys.get_state(worker)

        assert [%{state: :held, owner: ^worker}] =
                 Enum.filter(Deployer.Lock.list(), &(&1.name == name))

        # The application runs, the deployment is over and the lock is given back
        sname = :sys.get_state(worker).deployments[1].sname
        GenServer.cast(worker, {:application_running, sname})
        Process.sleep(200)
        assert Enum.filter(Deployer.Lock.list(), &(&1.name == name)) == []
      end
    end

    @tag :capture_log
    test "Check for new version - ignore ghosted version" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      ghosted_version = "2.0.0"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:ghosted_version_list, fn ^name -> [%{version: ghosted_version}] end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn _service ->
        {:ok, self()}
      end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> expect(:download_release, 1, fn _app_name, "1.0.0", _download_path ->
        :ok
      end)
      |> stub(:download_version_map, fn _app_name ->
        # Leave check deployment running for a few cycles
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          Process.send_after(pid, {:handle_ref_event, ref}, 100)
          %{version: ghosted_version, hash: "local", pre_commands: []}
        else
          %{version: "1.0.0", hash: "local", pre_commands: []}
        end
      end)

      Deployer.HotUpgradeMock
      |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end
    end

    @tag :capture_log
    test "Check for new version - hotupgrade - pre-commands" do
      name = "myelixir"
      language = "elixir"

      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # 0 -> check_deployment
        # 1 -> hotupgrade before upgrade
        # 2 -> after hotupgrade
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, release, attrs ->
        # 0 -> 1.0.0
        # 1 -> 2.0.0
        called = Process.get("set_current_version_map", 0)
        Process.put("set_current_version_map", called + 1)

        if called > 0 do
          # What the release asked for is what the version record is given to store
          send(pid, {:stored_config_change, release.hot_upgrade_config_change})
          send(pid, {:stored_attrs, attrs})
          send(pid, {:handle_ref_event, ref})
        end

        :ok
      end)

      secrets = %Foundation.Yaml.Secrets{
        adapter: Foundation.ConfigProvider.Secrets.OnePasswordConnect,
        path: "vaults/production/items/myelixir"
      }

      Deployer.MonitorMock
      # The application has secrets, so its node is given them again before the upgrade
      |> expect(:refresh_secrets, 1, fn _sname ->
        Process.put(:secrets_refreshed, true)
        :ok
      end)
      |> expect(:start_service, 1, fn _service ->
        {:ok, self()}
      end)
      |> expect(:stop_service, 1, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        reply_pre_commands({:ok, ["eval Migrate.run"]})
      end)

      Deployer.ReleaseMock
      |> expect(:download_version_map, 3, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        # Third time: the version check before the upgrade installs
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{
            version: to_version,
            hash: "local",
            pre_commands: ["eval Migrate.run"],
            hot_upgrade_config_change: true
          }
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :hot_upgrade}}
      end)
      # The release asks for it in current.json
      |> expect(:execute, 1, fn %Deployer.HotUpgrade.Execute{
                                  from_version: ^from_version,
                                  to_version: ^to_version,
                                  config_change: true
                                } ->
        send(pid, {:executed_after_refresh, Process.get(:secrets_refreshed)})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language,
                   secrets: secrets
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
        assert_receive {:stored_config_change, true}
        assert_receive {:executed_after_refresh, true}

        # The record of a hot upgrade names the version it came from, which is what finds
        # the relup that was kept for it
        assert_receive {:stored_attrs, [deployment: :hot_upgrade, from_version: ^from_version]}
      end
    end

    test "Failure on executing the hotupgrade - pre-commands" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # keep the version unchanged, triggering full deployment
        from_version
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      secrets = %Foundation.Yaml.Secrets{
        adapter: Foundation.ConfigProvider.Secrets.OnePasswordConnect,
        path: "vaults/production/items/myelixir"
      }

      Deployer.MonitorMock
      # The secrets could not be refreshed, the upgrade goes on with the ones the node has
      |> expect(:refresh_secrets, 1, fn _sname -> {:error, {:secrets, :node_not_updated}} end)
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: new deployment, after hotupgrade fails
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        reply_pre_commands({:ok, ["eval Migrate.run"]})
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # The release declines config_change
        %{
          version: to_version,
          hash: "local",
          pre_commands: ["eval Migrate.run"],
          hot_upgrade_config_change: false
        }
      end)
      |> stub(:download_release, fn _app_name, ^to_version, _download_path ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :hot_upgrade}}
      end)
      |> expect(:execute, 1, fn %Deployer.HotUpgrade.Execute{
                                  from_version: ^from_version,
                                  to_version: ^to_version,
                                  config_change: false
                                } ->
        {:error, "any"}
      end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 200,
                            name: name,
                            language: language,
                            secrets: secrets
                          })

                 assert_receive {:handle_ref_event, ^ref}, 1_000
               end
             end) =~ "Hot Upgrade failed, running for full deployment"
    end

    test "Failure on executing the hotupgrade - not installed, ghost the version" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> from_version end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 1, fn version_map ->
        # the version that failed has to be the ghosted one, the running version is fine
        assert version_map.version == to_version
        assert version_map.name == name

        send(pid, {:handle_ref_event, ref})
        {:ok, [version_map]}
      end)

      Deployer.MonitorMock
      # only the initial deployment, a hot upgrade that never installed anything must not
      # start a new instance
      |> expect(:start_service, 1, fn _service -> {:ok, self()} end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: to_version, hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, ^to_version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{} = check ->
        {:ok, %{check | deploy: :hot_upgrade}}
      end)
      # the release claimed it could hot upgrade and then failed before install_release,
      # so the node is still running from_version and there is nothing to recover from
      # The release does not say, which is not asking
      |> expect(:execute, 1, fn %Deployer.HotUpgrade.Execute{
                                  to_version: ^to_version,
                                  config_change: false
                                } ->
        {:error, {:not_installed, :make_relup}}
      end)

      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("version_ghosted")
      )

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _pid} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 1_000,
                       deploy_schedule_interval_ms: 100,
                       name: name,
                       language: language
                     })

            assert_receive {:handle_ref_event, ^ref}, 1_000

            # the version is ghosted in the worker state as well, so the next scheduled
            # deployment skips it instead of trying the same broken release again
            refute_receive {:handle_ref_event, ^ref}, 300
          end
        end)

      assert log =~ "Hot upgrade failed before the release was installed"
      assert log =~ "ghosting version #{to_version}"
      refute log =~ "running for full deployment"

      assert_received {"version_ghosted", payload}
      assert payload.node == node()
      assert payload.name == name
      assert payload.version == to_version
      assert payload.reason == "hot upgrade failed before install, reason: :make_relup"
    end

    test "A hot upgrade whose node cannot be reached deploys fully, no ghost" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # the start-up deployment, then the full deployment of the release
      |> expect(:start_service, 2, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      # a monitored app that is down, for example in a crash loop, cannot be connected to
      |> expect(:execute, 1, fn _execute -> {:error, {:unreachable, :not_connecting}} end)

      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("version_ghosted")
      )

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _pid} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 60_000,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            assert_receive {:started, new_sname}, 2_000
            assert new_sname != sname
          end
        end)

      assert log =~ "Hot Upgrade failed, running for full deployment"
      refute log =~ "ghosting version"
      refute_received {"version_ghosted", _payload}
    end

    for {mode, log_line} <- [
          failed: "Hot upgrade failed before the release was installed",
          no_reply: "did not finish within 1000 ms, stopping them"
        ] do
      @mode mode
      @log_line log_line
      @tag :slow
      test "Failure on the hotupgrade pre-commands (#{mode}) - do not upgrade, ghost the version" do
        name = "myelixir"
        language = "elixir"
        from_version = "1.0.0"
        to_version = "2.0.0"
        ref = make_ref()
        pid = self()

        Deployer.StatusMock
        |> expect(:list_installed_apps, fn _name -> [] end)
        |> stub(:current_version, fn _sname -> from_version end)
        |> expect(:update, 1, fn _sname -> :ok end)
        |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)
        |> expect(:add_ghosted_version, 1, fn version_map ->
          assert version_map.version == to_version

          send(pid, {:handle_ref_event, ref})
          {:ok, [version_map]}
        end)

        Deployer.MonitorMock
        # only the initial deployment, the running instance keeps serving from_version
        |> expect(:start_service, 1, fn service ->
          send(pid, {:started, service.sname})
          {:ok, self()}
        end)
        # only the empty start-up placeholder is terminated, never the running instance
        |> expect(:stop_service, 1, fn _name, nil -> :ok end)
        |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
          pre_commands_reply(@mode)
        end)
        # only a timeout stops the command, the other outcomes have already ended it
        |> expect(:cancel_pre_commands, if(@mode == :no_reply, do: 1, else: 0), fn _sname, _ref ->
          :ok
        end)

        Deployer.ReleaseMock
        |> stub(:download_version_map, fn _app_name ->
          %{version: to_version, hash: "local", pre_commands: ["eval Migrate.run"]}
        end)
        |> stub(:download_release, fn _app_name, ^to_version, _download_path -> :ok end)

        Deployer.HotUpgradeMock
        |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
        |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{} = check ->
          {:ok, %{check | deploy: :hot_upgrade}}
        end)
        # the migration did not run, so the release must not be installed
        |> expect(:execute, 0, fn _execute -> :ok end)

        Phoenix.PubSub.subscribe(
          Foundation.PubSub,
          Foundation.Notifications.topic("version_ghosted")
        )

        log =
          capture_log(fn ->
            with_mock System, [:passthrough],
              cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
              assert {:ok, _pid} =
                       Engine.Worker.start_link(%Engine.Worker{
                         deploy_rollback_timeout_ms: 1_000,
                         deploy_schedule_interval_ms: 100,
                         name: name,
                         language: language
                       })

              # the initial instance is up, so its own rollback timer does not fire
              assert_receive {:started, sname}, 1_000
              Engine.notify_application_running(sname)

              assert_receive {:handle_ref_event, ^ref}, 2_000

              refute_receive {:handle_ref_event, ^ref}, 300
            end
          end)

        assert log =~ @log_line
        assert log =~ "Hot upgrade failed before the release was installed"
        assert log =~ "reason: :pre_commands"
        assert log =~ "ghosting version #{to_version}"
        refute log =~ "running for full deployment"

        assert_received {"version_ghosted", %{version: ^to_version, reason: reason}}
        assert reason == "hot upgrade failed before install, reason: :pre_commands"
      end
    end

    test "The worker stays responsive and starts no second request while pre-commands run" do
      name = "myelixir"
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn _service -> {:ok, self()} end)
      # a migration that has not finished yet, the reply never comes in this test
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :pre_commands_requested)
        {:ok, make_ref()}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{} = check ->
        {:ok, %{check | deploy: :hot_upgrade}}
      end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive :pre_commands_requested, 1_000

        # several schedule ticks pass, the worker answers sys messages at once
        Process.sleep(300)

        assert %Engine.Worker{pending_pre_commands: %{release: %{version: "2.0.0"}}} =
                 :sys.get_state(worker, 100)
      end
    end

    test "A busy monitor is asked again without a new download, the release is not ghosted" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      # the mocks run in the worker, so its dictionary tracks whether the upgrade ran
      |> stub(:current_version, fn _sname ->
        if Process.get(:upgraded), do: "2.0.0", else: "1.0.0"
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      # only the empty start-up placeholder is terminated, never the running instance
      |> expect(:stop_service, 1, fn _name, nil -> :ok end)
      |> stub(:state, fn _sname -> %Deployer.Monitor{} end)
      |> expect(:start_pre_commands, 2, fn _sname, ["eval Migrate.run"], :new ->
        called = Process.get(:requests, 0)
        Process.put(:requests, called + 1)

        if called == 0,
          do: reply_pre_commands({:error, :busy}),
          else: reply_pre_commands({:ok, ["eval Migrate.run"]})
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      # the retry asks the monitor again, without a new download and check
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{} = check ->
        {:ok, %{check | deploy: :hot_upgrade}}
      end)
      |> expect(:execute, 1, fn _execute ->
        Process.put(:upgraded, true)
        send(pid, :upgraded)
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: "myelixir",
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)

        assert_receive :upgraded, 2_000
      end
    end

    for gone <- [:not_running, :noproc, :crashed] do
      @gone gone
      test "A monitor that is gone (#{gone}) falls back to a full deployment, no ghost" do
        pid = self()

        Deployer.StatusMock
        |> expect(:list_installed_apps, fn _name -> [] end)
        |> stub(:current_version, fn _sname -> "1.0.0" end)
        |> stub(:update, fn _sname -> :ok end)
        |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
        |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

        Deployer.MonitorMock
        # the start-up deployment, then the fallback full deployment
        |> expect(:start_service, 2, fn service ->
          send(pid, {:started, service.sname})
          {:ok, self()}
        end)
        |> stub(:stop_service, fn _name, _sname -> :ok end)
        |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
          first_pre_commands_reply(@gone)
        end)

        Deployer.ReleaseMock
        |> stub(:download_version_map, fn _app_name ->
          %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
        end)
        |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

        Deployer.HotUpgradeMock
        |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
        |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
        |> expect(:execute, 0, fn _execute -> :ok end)

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, _worker} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 60_000,
                     deploy_schedule_interval_ms: 50,
                     name: "myelixir",
                     language: "elixir"
                   })

          assert_receive {:started, sname}, 1_000
          Engine.notify_application_running(sname)

          assert_receive {:started, new_sname}, 2_000
          assert new_sname != sname
        end
      end
    end

    for change <- [:restart, :replica_ports] do
      @change change
      test "A #{change} while pre-commands run ends the request without a ghost or an upgrade" do
        pid = self()
        name = "myelixir"

        Deployer.StatusMock
        |> expect(:list_installed_apps, fn _name -> [] end)
        |> stub(:current_version, fn _sname -> "1.0.0" end)
        |> stub(:update, fn _sname -> :ok end)
        |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
        |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

        Deployer.MonitorMock
        |> stub(:start_service, fn service ->
          send(pid, {:started, service.sname})
          {:ok, self()}
        end)
        |> stub(:stop_service, fn _name, _sname -> :ok end)
        |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
          ref = make_ref()
          send(pid, {:requested, ref})
          {:ok, ref}
        end)
        # each change ends the request and stops its migration
        |> expect(:cancel_pre_commands, 1, fn _sname, _ref ->
          send(pid, :cancelled)
          :ok
        end)

        Deployer.ReleaseMock
        |> stub(:download_version_map, fn _app_name ->
          %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
        end)
        |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

        Deployer.HotUpgradeMock
        |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
        # only the first check offers a hot upgrade, later ones deploy fully
        |> stub(:check, fn %Deployer.HotUpgrade.Check{} = check ->
          called = Process.get(:checks, 0)
          Process.put(:checks, called + 1)
          deploy = if called == 0, do: :hot_upgrade, else: :full_deployment
          {:ok, %{check | deploy: deploy}}
        end)
        |> expect(:execute, 0, fn _execute -> :ok end)

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, worker} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 60_000,
                     deploy_schedule_interval_ms: 50,
                     name: name,
                     language: "elixir"
                   })

          assert_receive {:started, sname}, 1_000
          Engine.notify_application_running(sname)
          assert_receive {:requested, ref}, 1_000

          case @change do
            :restart ->
              Engine.Worker.restart_deployments(name)
              assert_receive :cancelled, 1_000

            :replica_ports ->
              Engine.Worker.updated_state_values(name, %{
                replica_ports: [%{key: "PORT", base: 5000}]
              })

              assert_receive :cancelled, 1_000
          end

          # a reply that arrives after the change is ignored
          send(worker, {:pre_commands_result, ref, {:ok, ["eval Migrate.run"]}})

          assert %Engine.Worker{pending_pre_commands: nil} = :sys.get_state(worker)
          assert Process.alive?(worker)
        end
      end
    end

    test "Adding a replica while pre-commands run keeps the request" do
      pid = self()
      name = "myelixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        ref = make_ref()
        send(pid, {:requested, ref})
        {:ok, ref}
      end)
      # the rollout stays on the instance, so its migration keeps running
      |> expect(:cancel_pre_commands, 0, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)
        assert_receive {:requested, ref}, 1_000

        Engine.Worker.updated_state_values(name, %{replicas: 2})

        assert %Engine.Worker{
                 current: 1,
                 replicas: 2,
                 deployments: %{1 => %{sname: ^sname}},
                 pending_pre_commands: %{ref: ^ref}
               } = :sys.get_state(worker)
      end
    end

    test "With two replicas, a monitored app that comes back after app_down takes the upgrade" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn sname ->
        if sname in Process.get(:upgraded, []), do: "2.0.0", else: "1.0.0"
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> stub(:start_pre_commands, fn sname, pre_commands, :new ->
        send(pid, {:requested, sname, pre_commands})
        ref = make_ref()
        send(self(), {:pre_commands_started, ref})

        # the first run is answered by the test, the empty-list retry at once
        if pre_commands == [],
          do: send(self(), {:pre_commands_result, ref, {:ok, []}}),
          else: send(pid, {:run_ref, sname, ref})

        {:ok, ref}
      end)
      |> expect(:cancel_pre_commands, 0, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> stub(:execute, fn execute ->
        Process.put(:upgraded, [execute.sname | Process.get(:upgraded, [])])
        send(pid, {:upgraded, execute.sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: "myelixir",
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000

        # a second replica already runs 1.0.0
        :sys.replace_state(worker, fn state ->
          %{
            state
            | replicas: 2,
              deployments:
                Map.put(state.deployments, 2, %Engine.Deployment{
                  state: :active,
                  sname: "myelixir-other"
                })
          }
        end)

        Engine.notify_application_running(sname)
        assert_receive {:run_ref, "myelixir-other", ref}, 1_000
        assert_received {:requested, "myelixir-other", ["eval Migrate.run"]}

        # the monitored app went down during the run, then comes back before the retry
        send(worker, {:pre_commands_result, ref, {:error, :app_down}})
        Engine.notify_application_running("myelixir-other")

        assert_receive {:requested, "myelixir-other", []}, 1_000
        assert_receive {:upgraded, "myelixir-other"}, 1_000
        refute_received {:requested, "myelixir-other", ["eval Migrate.run"]}
      end
    end

    test "Removing replicas keeps a pending request on a remaining instance current" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 1, fn version_map ->
        send(pid, :ghosted)
        {:ok, [version_map]}
      end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn sname, ["eval Migrate.run"], :new ->
        ref = make_ref()
        send(self(), {:pre_commands_started, ref})
        send(pid, {:run_ref, sname, ref})
        {:ok, ref}
      end)
      |> expect(:cancel_pre_commands, 0, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: "myelixir",
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000

        :sys.replace_state(worker, fn state ->
          %{
            state
            | replicas: 3,
              deployments:
                state.deployments
                |> Map.put(2, %Engine.Deployment{state: :active, sname: "myelixir-two"})
                |> Map.put(3, %Engine.Deployment{state: :active, sname: "myelixir-three"})
          }
        end)

        Engine.notify_application_running(sname)
        assert_receive {:run_ref, "myelixir-two", ref}, 1_000

        # instance 2 stays, so its request stays and its outcome still counts
        Engine.Worker.updated_state_values("myelixir", %{replicas: 2})

        assert %Engine.Worker{current: 2, pending_pre_commands: %{instance: 2}} =
                 :sys.get_state(worker)

        send(worker, {:pre_commands_result, ref, {:error, :pre_commands}})
        assert_receive :ghosted, 1_000
      end
    end

    test "Removing the replica that has a pending request stops its command" do
      pid = self()
      name = "myelixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :requested)
        {:ok, make_ref()}
      end)
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref ->
        send(pid, :cancelled)
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)
        assert_receive :requested, 1_000

        # the pending request belongs to instance 2 of 2
        :sys.replace_state(worker, fn state ->
          %{
            state
            | replicas: 2,
              current: 2,
              deployments: Map.put(state.deployments, 2, state.deployments[1]),
              pending_pre_commands: %{state.pending_pre_commands | instance: 2}
          }
        end)

        Engine.Worker.updated_state_values(name, %{replicas: 1})

        assert_receive :cancelled, 1_000
        assert %Engine.Worker{pending_pre_commands: nil, replicas: 1} = :sys.get_state(worker)
      end
    end

    test "Cancelling while pre-commands run stops the request and gives the lock back" do
      pid = self()
      name = "myelixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # only the initial deployment, the hot upgrade never starts a second instance
      |> expect(:start_service, 1, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      # only the empty start-up placeholder is terminated, never the running instance
      |> expect(:stop_service, 1, fn _name, nil -> :ok end)
      # a migration that has not finished yet, the reply never comes in this test. The
      # cancelled request is retried on the next tick, once with the lock given back
      |> expect(:start_pre_commands, 2, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :requested)
        {:ok, make_ref()}
      end)
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref ->
        send(pid, :cancelled)
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        # the initial instance is up, so its own rollback timer does not fire
        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)

        assert_receive :requested, 1_000

        # The engine worker holds the lock itself, as the real deployment would
        assert [%{name: ^name, state: :held}] =
                 Enum.filter(Lock.list(), &(&1.name == name))

        log =
          capture_log(fn ->
            Engine.Worker.cancel_deployment(name)
            assert_receive :cancelled, 1_000
          end)

        assert log =~ "Deployment of #{name} cancelled"
        assert %Engine.Worker{pending_pre_commands: nil} = :sys.get_state(worker, 100)

        # The lock was given back: the next schedule tick finds none held and deploys again
        assert_receive :requested, 1_000
      end
    end

    test "A timeout for an instance that is no longer current stops its command" do
      pid = self()
      name = "myelixir"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # every instance reports running, so no deployment's own rollback timer fires
      |> stub(:start_service, fn service ->
        Engine.notify_application_running(service.sname)
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :requested)
        {:ok, make_ref()}
      end)
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref ->
        send(pid, :cancelled)
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      # only the first check offers a hot upgrade, later ones deploy fully
      |> stub(:check, fn check ->
        called = Process.get(:checks, 0)
        Process.put(:checks, called + 1)
        {:ok, %{check | deploy: if(called == 0, do: :hot_upgrade, else: :full_deployment)}}
      end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 500,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir"
                 })

        assert_receive :requested, 1_000

        # the instance moves on while its command hangs
        :sys.replace_state(worker, fn state ->
          %{
            state
            | deployments: Map.update!(state.deployments, 1, &%{&1 | sname: "myelixir-other"})
          }
        end)

        assert_receive :cancelled, 2_000
      end
    end

    test "A monitor that stays busy until the timeout falls back to a full deployment" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      # no pre_command ran, so the release is not ghosted
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # the start-up deployment, then the fallback full deployment
      |> expect(:start_service, 2, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> stub(:state, fn _sname -> %Deployer.Monitor{} end)
      |> stub(:start_pre_commands, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :requested)
        reply_pre_commands({:error, :busy})
      end)
      # a request the monitor takes after the timeout is stopped at once
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _worker} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 500,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            assert_receive :requested, 1_000
            assert_receive :requested, 1_000
            assert_receive {:started, new_sname}, 2_000
            assert new_sname != sname
          end
        end)

      assert log =~ "did not start the pre-commands within 500 ms, deploying fully"
    end

    test "A crash-looping app falls back to a full deployment before the timeout, no ghost" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # the start-up deployment, then the fallback full deployment
      |> expect(:start_service, 2, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        reply_pre_commands({:error, :busy})
      end)
      |> stub(:state, fn _sname ->
        %Deployer.Monitor{current_pid: nil, status: :starting, consecutive_crash_count: 2}
      end)
      |> expect(:cancel_pre_commands, 0, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _worker} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 60_000,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            assert_receive {:started, new_sname}, 2_000
            assert new_sname != sname
          end
        end)

      assert log =~ "keeps crashing, deploying fully"
    end

    test "An app that crashed once is asked again, not deployed fully" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      # only the start-up deployment
      |> expect(:start_service, 1, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> stub(:start_pre_commands, fn _sname, ["eval Migrate.run"], :new ->
        send(pid, :requested)
        reply_pre_commands({:error, :busy})
      end)
      |> stub(:state, fn _sname ->
        %Deployer.Monitor{current_pid: nil, status: :starting, consecutive_crash_count: 1}
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      capture_log(fn ->
        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          assert {:ok, _worker} =
                   Engine.Worker.start_link(%Engine.Worker{
                     deploy_rollback_timeout_ms: 60_000,
                     deploy_schedule_interval_ms: 50,
                     name: "myelixir",
                     language: "elixir"
                   })

          assert_receive {:started, sname}, 1_000
          Engine.notify_application_running(sname)

          for _ <- 1..3, do: assert_receive(:requested, 1_000)
          refute_received {:started, _new_sname}
        end
      end)
    end

    test "A monitor that never starts the run falls back to a full deployment, no ghost" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # the start-up deployment, then the fallback full deployment
      |> expect(:start_service, 2, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      # the cast stays in the monitor's mailbox: no started message and no result
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        {:ok, make_ref()}
      end)
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _worker} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 500,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            assert_receive {:started, new_sname}, 2_000
            assert new_sname != sname
          end
        end)

      assert log =~ "did not start the pre-commands within 500 ms, deploying fully"
    end

    @tag :slow
    test "Time spent waiting on a busy monitor does not shorten the run" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        if Process.get(:upgraded), do: "2.0.0", else: "1.0.0"
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> expect(:stop_service, 1, fn _name, nil -> :ok end)
      |> stub(:state, fn _sname -> %Deployer.Monitor{} end)
      # busy for most of the 600 ms timeout, then a run that takes 400 ms
      |> stub(:start_pre_commands, fn _sname, ["eval Migrate.run"], :new ->
        first = Process.get(:first_request) || System.monotonic_time(:millisecond)
        Process.put(:first_request, first)

        if System.monotonic_time(:millisecond) - first < 400 do
          reply_pre_commands({:error, :busy})
        else
          ref = make_ref()
          send(self(), {:pre_commands_started, ref})

          Process.send_after(
            self(),
            {:pre_commands_result, ref, {:ok, ["eval Migrate.run"]}},
            400
          )

          {:ok, ref}
        end
      end)
      |> expect(:cancel_pre_commands, 0, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 1, fn _execute ->
        Process.put(:upgraded, true)
        send(pid, :upgraded)
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 600,
                   deploy_schedule_interval_ms: 50,
                   name: "myelixir",
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)

        assert_receive :upgraded, 3_000
      end
    end

    test "Pre-commands that ran before the app went down are not run again" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        if Process.get(:upgraded), do: "2.0.0", else: "1.0.0"
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> expect(:stop_service, 1, fn _name, nil -> :ok end)
      # the list runs once, the retry only waits for the app with an empty list
      |> expect(:start_pre_commands, 2, fn
        _sname, ["eval Migrate.run"], :new -> reply_pre_commands({:error, :app_down})
        _sname, [], :new -> reply_pre_commands({:ok, []})
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 1, fn _execute ->
        Process.put(:upgraded, true)
        send(pid, :upgraded)
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: "myelixir",
                   language: "elixir"
                 })

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)

        assert_receive :upgraded, 2_000
      end
    end

    test "An app that stays down after its pre-commands falls back to a full deployment" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      # the start-up deployment, then the fallback full deployment
      |> expect(:start_service, 2, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> stub(:state, fn _sname -> %Deployer.Monitor{} end)
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        reply_pre_commands({:error, :app_down})
      end)
      |> stub(:start_pre_commands, fn _sname, [], :new -> reply_pre_commands({:error, :busy}) end)
      |> expect(:cancel_pre_commands, 1, fn _sname, _ref -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "2.0.0", hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _worker} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 500,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            assert_receive {:started, new_sname}, 2_000
            assert new_sname != sname
          end
        end)

      assert log =~ "did not run again within 500 ms after its pre-commands, deploying fully"
    end

    test "A version map that moves on during the pre-commands is not installed" do
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      # the operator publishes 3.0.0 while the 2.0.0 migration runs
      |> expect(:start_pre_commands, 1, fn _sname, ["eval Migrate.run"], :new ->
        Process.put(:moved_on, true)
        reply_pre_commands({:ok, ["eval Migrate.run"]})
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        version = if Process.get(:moved_on), do: "3.0.0", else: "2.0.0"
        %{version: version, hash: "local", pre_commands: ["eval Migrate.run"]}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      # the first check offers a hot upgrade, the next one (for 3.0.0) deploys fully
      |> stub(:check, fn check ->
        called = Process.get(:checks, 0)
        Process.put(:checks, called + 1)
        {:ok, %{check | deploy: if(called == 0, do: :hot_upgrade, else: :full_deployment)}}
      end)
      |> expect(:execute, 0, fn _execute -> :ok end)

      log =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _worker} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 60_000,
                       deploy_schedule_interval_ms: 50,
                       name: "myelixir",
                       language: "elixir"
                     })

            assert_receive {:started, sname}, 1_000
            Engine.notify_application_running(sname)

            # the next deployment is for 3.0.0
            assert_receive {:started, _new_sname}, 2_000
          end
        end)

      assert log =~ "The version changed while the pre-commands ran"
    end

    test "A DOWN the worker is not waiting for is ignored" do
      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> nil end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: nil, hash: nil, pre_commands: []}
      end)

      assert {:ok, worker} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 60_000,
                 name: "myelixir",
                 language: "elixir"
               })

      # a monitor ref that code of the previous version set up during a relup
      send(worker, {:DOWN, make_ref(), :process, self(), :shutdown})

      assert %Engine.Worker{} = :sys.get_state(worker)
      assert Process.alive?(worker)
    end

    test "A worker that a relup could not update takes a restart before its next check" do
      name = "myelixir"
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "1.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   # no scheduled check lands during the test
                   deploy_schedule_interval_ms: 60_000,
                   name: name,
                   language: "elixir"
                 })

        :sys.replace_state(worker, &Map.delete(&1, :pending_pre_commands))

        Engine.Worker.restart_deployments(name)
        Engine.Worker.updated_state_values(name, %{replicas: 1})

        assert Process.alive?(worker)
        assert %{replicas: 1} = :sys.get_state(worker)
      end
    end

    test "A worker restarted with a state built by an older version runs" do
      name = "myelixir"
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> "1.0.0" end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> stub(:start_service, fn service ->
        send(pid, {:started, service.sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: "1.0.0", hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      # the supervisor restarts a worker with the start argument the old code built
      old_start_arg =
        Map.delete(
          %Engine.Worker{
            deploy_rollback_timeout_ms: 60_000,
            deploy_schedule_interval_ms: 50,
            name: name,
            language: "elixir"
          },
          :pending_pre_commands
        )

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        # what Engine.Worker.start_link/1 does, without the struct type on the argument
        assert {:ok, worker} =
                 GenServer.start_link(Engine.Worker, old_start_arg, name: String.to_atom(name))

        assert_receive {:started, sname}, 1_000
        Engine.notify_application_running(sname)

        # several schedule ticks read the field
        Process.sleep(300)

        assert Process.alive?(worker)
        assert %Engine.Worker{pending_pre_commands: nil} = :sys.get_state(worker)
      end
    end

    test "code_change adds the new fields to a state from an older version" do
      old_state =
        Map.drop(%Engine.Worker{name: "myelixir"}, [:pending_pre_commands, :readiness])

      assert {:ok,
              %Engine.Worker{
                name: "myelixir",
                pending_pre_commands: nil,
                readiness: %Foundation.Yaml.Readiness{type: :otp}
              }} = Engine.Worker.code_change("0.10.0", old_state, [])
    end
  end

  describe "Deployment Status" do
    @tag :capture_log
    test "Check deployment succeed and move to the next instance" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> expect(:stop_service, 2, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language,
                   replicas: 3
                 })

        assert_receive {:handle_ref_event, ^ref, sname}, 1_000

        module_name = String.to_atom(name)
        _state = :sys.get_state(module_name)
        Engine.notify_application_running(sname)
        state = :sys.get_state(module_name)

        assert state.current == 2
      end
    end

    @tag :capture_log
    test "Check deployment won't move to the next instance with invalid notification" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      test_event_ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update,
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          "2.0.0"
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, test_event_ref})
        end

        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 1 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

        module_name = String.to_atom(name)
        _state = :sys.get_state(module_name)
        # Send multiple invalid data combination
        Engine.notify_application_running("invalid_name-99")
        Engine.notify_application_running("invalid_name-1")
        Engine.notify_application_running("invalid_name-99")
        state = :sys.get_state(module_name)

        assert state.current == 1
      end
    end

    test "Deployment error while trying to download" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      test_event_ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update,
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          "2.0.0"
        else
          from_version
        end
      end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn _service ->
        {:ok, self()}
      end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> stub(:download_release, fn _app_name, version, _download_path
                                    when version in [from_version, to_version] ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_release", 0)
        Process.put("download_release", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, test_event_ref})
          {:error, :any}
        else
          :ok
        end
      end)

      Deployer.HotUpgradeMock
      |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language
                          })

                 assert_receive {:handle_ref_event, ^test_event_ref}, 1_000

                 module_name = String.to_atom(name)
                 state = :sys.get_state(module_name)

                 assert state.current == 1
               end
             end) =~ " Download and unpack error: {:error, :any} current_sname:"
    end
  end

  describe "Deployment manual version" do
    @tag :capture_log
    test "Configure Manual version from automatic" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      automatic_version = "2.0.0"
      manual_version = "1.0.0"
      manual_version_map = %{version: manual_version, hash: "local", pre_commands: []}

      Catalog.config_update("myelixir", %{
        Catalog.config("myelixir")
        | mode: :manual,
          manual_version: manual_version_map
      })

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First time: initialization version
        # Second time: check_deployment
        # Third time: manual deployment done
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          manual_version
        else
          automatic_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: start manual version
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: automatic_version, hash: "local", pre_commands: []}
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [manual_version, automatic_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^automatic_version,
                                to_version: ^manual_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 30_000,
                   deploy_schedule_interval_ms: 200,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end
    end

    @tag :capture_log
    test "Configure Automatic version from manual" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()

      automatic_version = "2.0.0"

      automatic_version_map = %{
        version: automatic_version,
        hash: "local",
        pre_commands: []
      }

      manual_version = "1.0.0"

      Catalog.config_update("myelixir", %{
        Catalog.config("myelixir")
        | mode: :automatic,
          manual_version: nil
      })

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First time: initialization version
        # Second time: check_deployment
        # Third time: automatic deployment done
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          automatic_version
        else
          manual_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: start manual version
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name -> automatic_version_map end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [automatic_version, manual_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^manual_version,
                                to_version: ^automatic_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 30_000,
                   deploy_schedule_interval_ms: 200,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000
      end
    end
  end

  describe "Deployment complete notification" do
    @tag :capture_log
    test "a full deployment reports the version it deployed" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      Deployer.MonitorMock
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      subscribe_to_deployment_complete()

      pid = start_worker(name)
      running_deployment(pid, sname, deploying?: true, terminating?: true)

      GenServer.cast(pid, {:application_running, sname})

      # the message is what every adapter renders, the payload key is there for the ones
      # that forward structured data
      assert_receive {"deployment_complete", payload}, 1_000
      assert payload.status == :ok
      assert payload.message == "Full deployment applied successfully, version 1.1.0"
      assert payload.version == "1.1.0"
    end

    @tag :capture_log
    test "a version put into service at start up is reported as well" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      subscribe_to_deployment_complete()

      pid = start_worker(name)

      # initialize_version/1 puts a version into service without a previous deployment to
      # terminate, so the flag is set and there is nothing to stop afterwards
      running_deployment(pid, sname, deploying?: true, terminating?: false)

      GenServer.cast(pid, {:application_running, sname})

      assert_receive {"deployment_complete", payload}, 1_000
      assert payload.message == "Full deployment applied successfully, version 1.1.0"
    end

    @tag :capture_log
    test "a report with nothing waiting for it is not announced as a deployment" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      subscribe_to_deployment_complete()

      pid = start_worker(name)
      running_deployment(pid, sname, deploying?: false, terminating?: false)

      GenServer.cast(pid, {:application_running, sname})

      # a crash restart, a restart asked for from the UI and a hot upgrade all report an
      # application running with nothing waiting for it, and the hot upgrade has already
      # sent its own notification with the versions it moved between
      refute_receive {"deployment_complete", _payload}, 300
    end

    @tag :capture_log
    test "a hot upgrade does not close a window the start up left open" do
      # Monitors live in a separate supervision tree, so an engine worker restart while the
      # monitor still starts the application arms the rollback window. The hot upgrade that
      # follows must not take that window
      name = "myelixir"
      sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(sname)

      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      test_pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: from_version, sname: sname}]
      end)
      |> stub(:current_version, fn _sname ->
        # 0 -> initialize_version, 1 -> check_deployment, 2 -> hot upgrade,
        # 3 -> the upgrade result, which is what says the upgrade succeeded
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2, do: to_version, else: from_version
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname,
                                                _release,
                                                deployment: :hot_upgrade,
                                                from_version: _from_version ->
        send(test_pid, {:handle_ref_event, ref})
        :ok
      end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^sname} -> {:error, {:already_started, self()}} end)
      |> stub(:state, fn ^sname ->
        %Deployer.Monitor{sname: sname, current_pid: self(), status: :starting}
      end)
      # no pre_commands, so the monitor is not asked to run any
      |> expect(:start_pre_commands, 0, fn _sname, _release, :new -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: to_version, hash: "local", pre_commands: []}
      end)
      |> expect(:download_release, 1, fn _app_name, ^to_version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
      # The release does not ask for config_change
      |> expect(:execute, 1, fn %Deployer.HotUpgrade.Execute{
                                  to_version: ^to_version,
                                  config_change: false
                                } ->
        :ok
      end)

      subscribe_to_deployment_complete()

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: "elixir"
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        # the upgrade reported itself with the versions it moved between, and the window
        # the start up left open must not turn the report it triggers into a full
        # deployment of 2.0.0
        refute_receive {"deployment_complete", _payload}, 300
      end
    end

    @tag :capture_log
    test "the same deployment is not reported twice" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      Deployer.MonitorMock
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      subscribe_to_deployment_complete()

      pid = start_worker(name)
      running_deployment(pid, sname, deploying?: true, terminating?: true)

      GenServer.cast(pid, {:application_running, sname})
      assert_receive {"deployment_complete", _payload}, 1_000

      # the application reporting running again, e.g. after a crash restart, finds the
      # deployment already completed
      GenServer.cast(pid, {:application_running, sname})
      refute_receive {"deployment_complete", _payload}, 300

      assert %Deployer.Engine.Deployment{timer_ref: nil, deploying?: false} =
               :sys.get_state(pid).deployments[1]
    end

    defp subscribe_to_deployment_complete do
      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("deployment_complete")
      )
    end

    defp start_worker(name) do
      assert {:ok, pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 60_000,
                 name: name,
                 language: "elixir"
               })

      pid
    end

    # deploying? is set where a version is put into service, and a full deployment is the
    # case that also leaves a previous deployment waiting to be terminated
    defp running_deployment(pid, sname, deploying?: deploying?, terminating?: terminating?) do
      :sys.replace_state(pid, fn state ->
        deployment = %{
          state.deployments[state.current]
          | sname: sname,
            state: :active,
            timer_ref: Process.send_after(pid, :ignored, 60_000),
            deploying?: deploying?
        }

        %{
          state
          | deployments: Map.put(state.deployments, state.current, deployment),
            deployment_to_terminate: if(terminating?, do: %Deployer.Engine.Deployment{})
        }
      end)
    end
  end

  describe "Application ready notification" do
    @tag :capture_log
    test "a report that is not a deployment is still announced as ready" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      subscribe_to_application_ready()
      subscribe_to_deployment_complete()

      pid = start_worker(name)
      running_deployment(pid, sname, deploying?: false, terminating?: false)

      GenServer.cast(pid, {:application_running, sname})

      # a crash restart and a restart asked for from the UI put the application back into
      # service without deploying anything, and this is the event that reports them
      assert_receive {"application_ready", payload}, 1_000
      assert payload.sname == sname
      assert payload.node == node()
      assert payload.version == "1.1.0"

      refute_receive {"deployment_complete", _payload}, 300
    end

    @tag :capture_log
    test "a deployment is announced as ready as well as complete" do
      name = "myelixir"
      sname = Catalog.create_sname(name)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn ^sname -> "1.1.0" end)

      Deployer.MonitorMock
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      subscribe_to_application_ready()
      subscribe_to_deployment_complete()

      pid = start_worker(name)
      running_deployment(pid, sname, deploying?: true, terminating?: true)

      GenServer.cast(pid, {:application_running, sname})

      assert_receive {"deployment_complete", _payload}, 1_000
      assert_receive {"application_ready", %{version: "1.1.0"}}, 1_000
    end

    defp subscribe_to_application_ready do
      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("application_ready")
      )
    end

    defp subscribe_to_deployment_rollback do
      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("deployment_rollback")
      )
    end
  end

  describe "Ghosted version list" do
    @tag :capture_log
    test "The worker takes the new list from the broadcast" do
      name = "myelixir"
      ghosted = %Foundation.Catalog.Version{version: "2.0.0", name: name}

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> expect(:ghosted_version_list, 1, fn ^name -> [ghosted] end)

      assert {:ok, pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 60_000,
                 name: name,
                 language: "elixir"
               })

      # read on start up, not handed in by whoever started the worker
      assert :sys.get_state(pid).ghosted_version_list == [ghosted]

      Phoenix.PubSub.broadcast(
        Deployer.PubSub,
        "deployex::ghosted_versions::#{name}",
        {:ghosted_versions_updated, Node.self(), name, []}
      )

      # the worker consults its own copy on every deployment check, so that is what has to
      # end up changed
      # :sys.get_state queues behind the broadcast the worker was just sent, so by the time
      # it replies the message has been handled
      assert :sys.get_state(pid).ghosted_version_list == []
    end

    @tag :capture_log
    test "A change made while the worker starts up is not lost" do
      name = "myelixir"
      ghosted = %Foundation.Catalog.Version{version: "2.0.0", name: name}
      test_pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      # stands in for a change landing between the subscribe and the read. Subscribing first
      # is what turns it into a message the worker still gets, rather than a lost update
      |> expect(:subscribe_ghosted_versions, fn ^name ->
        :ok = Phoenix.PubSub.subscribe(Deployer.PubSub, "deployex::ghosted_versions::#{name}")

        Phoenix.PubSub.broadcast(
          Deployer.PubSub,
          "deployex::ghosted_versions::#{name}",
          {:ghosted_versions_updated, Node.self(), name, [ghosted]}
        )

        send(test_pid, :subscribed)
        :ok
      end)
      |> expect(:ghosted_version_list, 1, fn ^name -> [] end)

      assert {:ok, pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 60_000,
                 name: name,
                 language: "elixir"
               })

      assert_receive :subscribed

      # the read returned the list from before the change, the message carries the change
      assert :sys.get_state(pid).ghosted_version_list == [ghosted]
    end

    @tag :capture_log
    test "The worker ignores a change made on another node" do
      name = "myelixir"
      ghosted = %Foundation.Catalog.Version{version: "2.0.0", name: name}

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> expect(:ghosted_version_list, 1, fn ^name -> [ghosted] end)

      assert {:ok, pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 deploy_rollback_timeout_ms: 60_000,
                 deploy_schedule_interval_ms: 60_000,
                 name: name,
                 language: "elixir"
               })

      # read on start up, not handed in by whoever started the worker
      assert :sys.get_state(pid).ghosted_version_list == [ghosted]

      Phoenix.PubSub.broadcast(
        Deployer.PubSub,
        "deployex::ghosted_versions::#{name}",
        {:ghosted_versions_updated, :other@node, name, []}
      )

      # the ghosted list is stored by the instance that owns the application, another node
      # changing its own says nothing about this one
      assert :sys.get_state(pid).ghosted_version_list == [ghosted]
    end
  end

  describe "Deployment rollback" do
    @tag :capture_log
    test "Rollback a version after timeout" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      version_to_rollback = "1.0.0"
      version_to_ghost = "2.0.0"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> version_to_ghost end)
      |> expect(:update, fn _sname -> :ok end)
      |> expect(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> expect(:current_version_map, 1, fn _sname ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 1, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, fn _service ->
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname ->
        send(pid, {:handle_ref_event, ref})
        :ok
      end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)
      |> expect(:download_release, fn _app_name, version, _download_path
                                      when version in [version_to_ghost, version_to_rollback] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 50,
                   deploy_schedule_interval_ms: 200,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        module_name = String.to_atom(name)
        state = :sys.get_state(module_name)
        assert Enum.any?(state.ghosted_version_list, &(&1.version == version_to_ghost))
        assert state.current == 1
      end
    end

    @tag :capture_log
    test "Rollback after timeout on initial boot keeps the engine alive" do
      # When the engine initializes with an installed application, the rollback
      # timer is armed without a previous deployment to terminate. If the
      # application never reports running, the rollback must reset the instance
      # to an empty deployment instead of corrupting the state.
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(sname)
      version_to_ghost = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> version_to_ghost end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version_to_ghost, sname: sname}]
      end)
      |> expect(:current_version_map, 1, fn _sname ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 1, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^sname} -> {:ok, self()} end)
      |> expect(:stop_service, fn _name, ^sname ->
        send(pid, {:handle_ref_event, ref})
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker_pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 100,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        # Let the engine run a few schedule cycles after the rollback
        :timer.sleep(300)

        assert Process.alive?(worker_pid)

        state = :sys.get_state(String.to_atom(name))
        assert %Deployer.Engine.Deployment{sname: nil} = state.deployments[1]
        assert Enum.any?(state.ghosted_version_list, &(&1.version == version_to_ghost))
      end
    end

    @tag :capture_log
    test "A rollback timeout queued behind the running report keeps a single replica running" do
      name = "myelixir"
      pid = self()
      sname = Catalog.create_sname(name)
      FixtureFiles.create_bin_files(sname)
      version = "1.2.3"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> stub(:current_version, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname}]
      end)
      |> stub(:current_version_map, fn _sname ->
        %{version: version, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn %{sname: ^sname} ->
        send(pid, :started)
        {:ok, self()}
      end)
      |> expect(:stop_service, 0, fn _name, _sname -> :ok end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version, hash: "local", pre_commands: []}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir",
                   replicas: 1
                 })

        assert_receive :started, 1_000
        assert %{timer_ref: timer_ref} = :sys.get_state(worker).deployments[1]
        assert timer_ref

        # The worker is busy when the report arrives, and the timer fires right behind it
        :sys.suspend(worker)
        Engine.notify_application_running(sname)
        send(worker, {:timeout_rollback, 1, sname})

        log =
          capture_log(fn ->
            :sys.resume(worker)
            :sys.get_state(worker)
          end)

        assert log =~
                 "The rollback window of sname: #{sname} closed before its timeout was handled"

        # Some ticks later the instance still runs its version
        Process.sleep(200)
        state = :sys.get_state(worker)
        assert %{sname: ^sname, timer_ref: nil} = state.deployments[1]
        assert state.ghosted_version_list == []
      end
    end

    @tag :capture_log
    test "A cancel taken just before the running report keeps the version that became ready" do
      name = "myelixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      # The version of the instance is the new one once the deployment has started it
      |> stub(:current_version, fn _sname ->
        if Process.get("start_service", 0) > 1, do: to_version, else: from_version
      end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> stub(:current_version_map, fn _sname ->
        %{version: to_version, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)
        send(pid, {:started, called, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(pid, {:stopped, sname})
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)
        version = if called > 0, do: to_version, else: from_version
        %{version: version, hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir",
                   replicas: 1
                 })

        assert_receive {:started, 0, first_sname}, 1_000
        GenServer.cast(worker, {:application_running, first_sname})

        # The new version deploys with its window open and the lock held
        assert_receive {:started, 1, new_sname}, 1_000
        assert [%{state: :held, owner: ^worker}] = Enum.filter(Lock.list(), &(&1.name == name))

        # The cancel is taken first, and the running report is queued before the rollback it sends
        :sys.suspend(worker)
        Engine.Worker.cancel_deployment(name)
        GenServer.cast(worker, {:application_running, new_sname})
        :sys.resume(worker)

        Process.sleep(200)
        state = :sys.get_state(worker)
        assert %{sname: ^new_sname, timer_ref: nil} = state.deployments[1]
        refute_received {:stopped, ^new_sname}
        assert state.ghosted_version_list == []

        # The deployment is over, so the next tick gives the lock back
        assert Enum.filter(Lock.list(), &(&1.name == name)) == []
      end
    end

    @tag :capture_log
    test "A cancel while the window is open ghosts the new version and goes back to the previous one" do
      name = "myelixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn sname -> Process.get({:version, sname}) end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn _sname, _release, _attrs -> :ok end)
      |> stub(:current_version_map, fn _sname ->
        %{version: to_version, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 1, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)
        Process.put({:version, sname}, if(called > 0, do: to_version, else: from_version))
        send(pid, {:started, called, sname})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(pid, {:stopped, sname})
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)
        version = if called > 0, do: to_version, else: from_version
        %{version: version, hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, worker} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 60_000,
                   deploy_schedule_interval_ms: 50,
                   name: name,
                   language: "elixir",
                   replicas: 1
                 })

        assert_receive {:started, 0, first_sname}, 1_000
        GenServer.cast(worker, {:application_running, first_sname})

        assert_receive {:started, 1, new_sname}, 1_000
        assert [%{state: :held, owner: ^worker}] = Enum.filter(Lock.list(), &(&1.name == name))

        # No running report: the cancel rolls the window back
        Engine.Worker.cancel_deployment(name)
        assert_receive {:stopped, ^new_sname}, 1_000

        Process.sleep(200)
        state = :sys.get_state(worker)
        assert %{sname: ^first_sname} = state.deployments[1]
        assert Enum.any?(state.ghosted_version_list, &(&1.version == to_version))
        assert Enum.filter(Lock.list(), &(&1.name == name)) == []
      end
    end

    @tag :capture_log
    test "Invalid rollback message" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn _service ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref})
        end

        {:ok, self()}
      end)
      |> expect(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        module_name = String.to_atom(name)
        _state = :sys.get_state(module_name)

        send(pid, {:timeout_rollback, 1, make_ref()})
        state = :sys.get_state(module_name)

        assert state.current == 1
      end
    end

    test "Rolling back a version" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      version_to_ghost = "2.0.0"

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname -> version_to_ghost end)
      |> expect(:update, 1, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 1, fn _sname, _release, _attrs -> :ok end)
      |> expect(:current_version_map, 1, fn _sname ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)
      |> expect(:add_ghosted_version, 1, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> expect(:start_service, 1, fn _service -> {:ok, self()} end)
      |> expect(:stop_service, fn _name, _sname ->
        send(pid, {:handle_ref_event, ref})
        :ok
      end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: version_to_ghost, hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, ^version_to_ghost, _download_path ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

      Phoenix.PubSub.subscribe(
        Foundation.PubSub,
        Foundation.Notifications.topic("version_ghosted")
      )

      logs =
        capture_log(fn ->
          with_mock System, [:passthrough],
            cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
            assert {:ok, _pid} =
                     Engine.Worker.start_link(%Engine.Worker{
                       deploy_rollback_timeout_ms: 50,
                       deploy_schedule_interval_ms: 200,
                       name: name,
                       language: language,
                       replica_ports: [%{key: "PORT1", base: 1}]
                     })

            assert_receive {:handle_ref_event, ^ref}, 1_000

            module_name = String.to_atom(name)
            state = :sys.get_state(module_name)
            assert Enum.any?(state.ghosted_version_list, &(&1.version == version_to_ghost))
            assert state.current == 1
          end
        end)

      assert logs =~ "base: 2"
      assert logs =~ "key: \"PORT1\""
      assert logs =~ "is not stable, ghosting version"

      assert_received {"version_ghosted", payload}
      assert payload.node == node()
      assert payload.name == name
      assert payload.version == version_to_ghost
      assert payload.reason == "not running within deploy_rollback_timeout_ms"
    end
  end

  describe "Config updates" do
    @tag :capture_log
    test "Check restart deployments requested" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language,
                   replicas: 3
                 })

        assert_receive {:handle_ref_event, ^ref, _sname}, 1_000

        module_name = String.to_atom(name)
        _state = :sys.get_state(module_name)

        Engine.Worker.restart_deployments(name)
        # Check the State is fully restarted and ready to deploy again
        assert %Deployer.Engine.Worker{
                 replicas: 3,
                 current: 1,
                 deployments: %{
                   1 => %Deployer.Engine.Deployment{
                     ports: [],
                     state: :init,
                     sname: nil,
                     timer_ref: nil
                   },
                   2 => %Deployer.Engine.Deployment{
                     ports: [],
                     state: :init,
                     sname: nil,
                     timer_ref: nil
                   },
                   3 => %Deployer.Engine.Deployment{
                     ports: [],
                     state: :init,
                     sname: nil,
                     timer_ref: nil
                   }
                 },
                 # 2.0.0 is in its window, the previous version stays as its fallback
                 deployment_to_terminate: %Deployer.Engine.Deployment{state: :active}
               } = :sys.get_state(module_name)
      end
    end

    @tag :capture_log
    test "Update value" do
      name = "myelixir"
      language = "elixir"

      ref = make_ref()
      pid = self()
      sname = Catalog.create_sname("myelixir")
      FixtureFiles.create_bin_files(sname)
      version = "1.2.3"

      secrets = %Foundation.Yaml.Secrets{
        adapter: Foundation.ConfigProvider.Secrets.OnePasswordConnect,
        path: "vaults/production/items/myelixir"
      }

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [sname] end)
      |> expect(:current_version, 2, fn _sname -> version end)
      |> expect(:history_version_list, fn _name, _options ->
        [%Catalog.Version{version: version, sname: sname}]
      end)

      Deployer.MonitorMock
      # The secrets setting of the application goes to the monitor that starts it
      |> expect(:start_service, 1, fn %{sname: ^sname, secrets: ^secrets} ->
        send(pid, {:handle_ref_event, ref})
        {:ok, self()}
      end)

      Deployer.ReleaseMock
      |> expect(:download_version_map, 0, fn _app_name -> nil end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        assert {:ok, _pid} =
                 Engine.Worker.start_link(%Engine.Worker{
                   deploy_rollback_timeout_ms: 1_000,
                   deploy_schedule_interval_ms: 100,
                   name: name,
                   language: language,
                   secrets: secrets
                 })

        assert_receive {:handle_ref_event, ^ref}, 1_000

        module_name = String.to_atom(name)

        Engine.Worker.updated_state_values(name, %{deploy_rollback_timeout_ms: 5_000})

        assert %Deployer.Engine.Worker{deploy_rollback_timeout_ms: 5_000} =
                 :sys.get_state(module_name)

        Engine.Worker.updated_state_values(name, %{language: "gleam"})
        assert %Deployer.Engine.Worker{language: "gleam"} = :sys.get_state(module_name)

        Engine.Worker.updated_state_values(name, %{deploy_schedule_interval_ms: 5_000})

        assert %Deployer.Engine.Worker{deploy_schedule_interval_ms: 5_000} =
                 :sys.get_state(module_name)

        Engine.Worker.updated_state_values(name, %{env: ["any=abc"]})
        assert %Deployer.Engine.Worker{env: ["any=abc"]} = :sys.get_state(module_name)

        # A changed secrets setting is used by the next deployment
        Engine.Worker.updated_state_values(name, %{secrets: nil})
        assert %Deployer.Engine.Worker{secrets: nil} = :sys.get_state(module_name)
      end
    end

    @tag :capture_log
    test "Check Add replicas (Without replica_ports)" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language,
                            replicas: 3
                          })

                 assert_receive {:handle_ref_event, ^ref, sname}, 1_000

                 module_name = String.to_atom(name)
                 _state = :sys.get_state(module_name)

                 Engine.notify_application_running(sname)

                 Engine.Worker.updated_state_values(name, %{replicas: 5})
                 # Check the State is fully restarted and ready to deploy again
                 assert %Deployer.Engine.Worker{
                          replicas: 5,
                          current: 2,
                          deployments: %{
                            1 => %Deployer.Engine.Deployment{
                              ports: [],
                              sname: _sname,
                              state: :active,
                              timer_ref: _timer_ref
                            },
                            2 => %Deployer.Engine.Deployment{
                              ports: [],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            3 => %Deployer.Engine.Deployment{
                              ports: [],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            4 => %Deployer.Engine.Deployment{
                              ports: [],
                              state: :init,
                              sname: nil,
                              timer_ref: nil
                            },
                            5 => %Deployer.Engine.Deployment{
                              ports: [],
                              state: :init,
                              sname: nil,
                              timer_ref: nil
                            }
                          },
                          deployment_to_terminate: nil
                        } = :sys.get_state(module_name)
               end
             end) =~ "Adding new replicas for myelixir"
    end

    @tag :capture_log
    test "Check Add replicas (With replica_ports)" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language,
                            replicas: 3,
                            replica_ports: [%{key: "PORT", base: 6000}]
                          })

                 assert_receive {:handle_ref_event, ^ref, sname}, 1_000

                 module_name = String.to_atom(name)
                 _state = :sys.get_state(module_name)

                 Engine.notify_application_running(sname)

                 Engine.Worker.updated_state_values(name, %{replicas: 5})
                 # Check the State is fully restarted and ready to deploy again
                 assert %Deployer.Engine.Worker{
                          replicas: 5,
                          current: 2,
                          deployments: %{
                            1 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6003, key: "PORT"}],
                              sname: _sname,
                              state: :active,
                              timer_ref: _timer_ref
                            },
                            2 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6001, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            3 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6002, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            4 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6004, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            5 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6005, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            }
                          },
                          deployment_to_terminate: nil
                        } = :sys.get_state(module_name)
               end
             end) =~ "Adding new replicas for myelixir"
    end

    @tag :capture_log
    test "Check Remove replicas (With replica_ports)" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language,
                            replicas: 3,
                            replica_ports: [%{key: "PORT", base: 6000}]
                          })

                 assert_receive {:handle_ref_event, ^ref, sname}, 1_000

                 module_name = String.to_atom(name)
                 _state = :sys.get_state(module_name)

                 Engine.notify_application_running(sname)

                 Engine.Worker.updated_state_values(name, %{replicas: 2})
                 # Instance 2 stays, so the rollout goes on there
                 assert %Deployer.Engine.Worker{
                          replicas: 2,
                          current: 2,
                          deployments: %{
                            1 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6003, key: "PORT"}],
                              sname: _sname,
                              state: :active,
                              timer_ref: _timer_ref
                            },
                            2 => %Deployer.Engine.Deployment{
                              ports: [%{base: 6001, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            }
                          },
                          deployment_to_terminate: nil
                        } = :sys.get_state(module_name)
               end
             end) =~ "Removing replicas for myelixir"
    end

    test "Check Change replica ports (it forces to restart the deployment)" do
      name = "myelixir"
      language = "elixir"
      from_version = "1.0.0"
      to_version = "2.0.0"
      ref = make_ref()
      pid = self()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn _sname ->
        # First 2 calls are the starting process and update
        # the next ones should be the new version
        called = Process.get("current_version", 0)
        Process.put("current_version", called + 1)

        if called > 2 do
          to_version
        else
          from_version
        end
      end)
      |> expect(:update, 2, fn _sname -> :ok end)
      |> expect(:set_current_version_map, 2, fn _sname, _release, _attrs -> :ok end)

      Deployer.MonitorMock
      |> expect(:start_service, 2, fn %{sname: sname} ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("start_service", 0)
        Process.put("start_service", called + 1)

        if called > 0 do
          send(pid, {:handle_ref_event, ref, sname})
        end

        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)
      |> expect(:start_pre_commands, 0, fn _sname, _release, _type -> {:ok, make_ref()} end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        # First time: initialization
        # Second time: new deployment
        called = Process.get("download_version_map", 0)
        Process.put("download_version_map", called + 1)

        if called > 0 do
          %{version: to_version, hash: "local", pre_commands: []}
        else
          %{version: from_version, hash: "local", pre_commands: []}
        end
      end)
      |> expect(:download_release, 2, fn _app_name, version, _download_path
                                         when version in [from_version, to_version] ->
        :ok
      end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> expect(:check, 1, fn %Deployer.HotUpgrade.Check{
                                from_version: ^from_version,
                                to_version: ^to_version
                              } = check ->
        {:ok, %{check | deploy: :full_deployment}}
      end)

      assert capture_log(fn ->
               with_mock System, [:passthrough],
                 cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
                 assert {:ok, _pid} =
                          Engine.Worker.start_link(%Engine.Worker{
                            deploy_rollback_timeout_ms: 1_000,
                            deploy_schedule_interval_ms: 100,
                            name: name,
                            language: language,
                            replicas: 3,
                            replica_ports: [%{key: "PORT", base: 6000}]
                          })

                 assert_receive {:handle_ref_event, ^ref, sname}, 1_000

                 module_name = String.to_atom(name)
                 _state = :sys.get_state(module_name)

                 Engine.notify_application_running(sname)

                 Engine.Worker.updated_state_values(name, %{
                   replica_ports: [%{base: 7000, key: "PORT"}]
                 })

                 # Check the State is fully restarted and ready to deploy again
                 assert %Deployer.Engine.Worker{
                          replicas: 3,
                          current: 2,
                          deployments: %{
                            1 => %Deployer.Engine.Deployment{
                              ports: [%{base: 7000, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            2 => %Deployer.Engine.Deployment{
                              ports: [%{base: 7001, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            },
                            3 => %Deployer.Engine.Deployment{
                              ports: [%{base: 7002, key: "PORT"}],
                              sname: nil,
                              state: :init,
                              timer_ref: nil
                            }
                          },
                          deployment_to_terminate: nil
                        } = :sys.get_state(module_name)
               end
             end) =~ "Updating replica ports for myelixir"
    end
  end

  describe "Config changes during a rollback window" do
    # Every replica runs 1.0.0, then 2.0.0 is published and its full deployment opens a window
    # on instance 1. The versions live in an agent, so each sname reports what was deployed to it
    defp open_window(name, replicas, rollback_timeout_ms \\ 60_000) do
      test_pid = self()
      {:ok, versions} = Agent.start_link(fn -> %{release: "1.0.0"} end)

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> [] end)
      |> stub(:current_version, fn sname -> Agent.get(versions, &Map.get(&1, sname)) end)
      |> stub(:update, fn _sname -> :ok end)
      |> stub(:set_current_version_map, fn sname, release, _attrs ->
        Agent.update(versions, &Map.put(&1, sname, release.version))
      end)
      |> stub(:current_version_map, fn sname ->
        %{version: Agent.get(versions, &Map.get(&1, sname)), hash: "local", pre_commands: []}
      end)
      |> stub(:add_ghosted_version, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname, ports: ports} ->
        send(test_pid, {:started, sname, ports})
        {:ok, self()}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(test_pid, {:stopped, sname})
        :ok
      end)

      Deployer.ReleaseMock
      |> stub(:download_version_map, fn _app_name ->
        %{version: Agent.get(versions, & &1.release), hash: "local", pre_commands: []}
      end)
      |> stub(:download_release, fn _app_name, _version, _download_path -> :ok end)

      Deployer.HotUpgradeMock
      |> stub(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)
      |> stub(:check, fn check -> {:ok, %{check | deploy: :full_deployment}} end)

      {:ok, worker_pid} =
        Engine.Worker.start_link(%Engine.Worker{
          replicas: replicas,
          replica_ports: [%{key: "PORT", base: 4000}],
          deploy_rollback_timeout_ms: rollback_timeout_ms,
          deploy_schedule_interval_ms: 50,
          name: name,
          language: "elixir"
        })

      snames =
        for _instance <- 1..replicas do
          assert_receive {:started, sname, _ports}, 1_000
          Engine.notify_application_running(sname)
          sname
        end

      Agent.update(versions, &Map.put(&1, :release, "2.0.0"))

      assert_receive {:started, new_sname, _ports}, 1_000
      [first_sname | _] = snames

      assert %{current: 1, deployment_to_terminate: %{sname: ^first_sname}} =
               :sys.get_state(worker_pid)

      {worker_pid, snames, new_sname}
    end

    # The report of the window on instance 1 moves the rollout to instance 2, whose window opens
    defp move_window_to_instance_2(worker_pid, [first_sname, second_sname | _], new_sname) do
      Engine.notify_application_running(new_sname)
      assert_receive {:stopped, ^first_sname}, 1_000
      assert_receive {:started, window_sname, _ports}, 1_000

      assert %{current: 2, deployment_to_terminate: %{sname: ^second_sname}} =
               :sys.get_state(worker_pid)

      window_sname
    end

    @tag :capture_log
    @tag :slow
    test "Restarting the deployments keeps the previous version when the new one fails" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, [previous_sname, second_sname], new_sname} = open_window(name, 2, 500)

        assert %{deployment_to_terminate: %{ports: previous_ports}} = :sys.get_state(worker_pid)

        Engine.Worker.restart_deployments(name)

        # No instance takes the ports the previous version holds
        assert %{
                 current: 1,
                 deployments: %{1 => %{sname: nil, ports: ports}, 2 => %{sname: nil}},
                 deployment_to_terminate: %{sname: ^previous_sname, ports: ^previous_ports},
                 available_ports: []
               } = :sys.get_state(worker_pid)

        refute ports == previous_ports
        assert_received {:stopped, ^new_sname}
        assert_received {:stopped, ^second_sname}
        refute_received {:stopped, ^previous_sname}

        # The window opens again on instance 1, the new version never reports running
        assert_receive {:started, window_sname, ^ports}, 1_000
        assert_receive {:stopped, ^window_sname}, 1_000

        assert %{deployments: %{1 => %{sname: ^previous_sname}}, deployment_to_terminate: nil} =
                 :sys.get_state(worker_pid)

        refute_received {:stopped, ^previous_sname}
      end
    end

    @tag :capture_log
    test "Changing the replica ports moves the previous version to the spare set" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, [previous_sname], new_sname} = open_window(name, 1)

        Engine.Worker.updated_state_values(name, %{replica_ports: [%{key: "PORT", base: 5000}]})

        assert %{
                 deployments: %{1 => %{sname: nil, ports: [%{key: "PORT", base: 5000}]}},
                 deployment_to_terminate: %{
                   sname: ^previous_sname,
                   ports: [%{key: "PORT", base: 5001}]
                 },
                 available_ports: []
               } = :sys.get_state(worker_pid)

        assert_received {:stopped, ^new_sname}
        assert_received {:stopped, ^previous_sname}
        assert_received {:started, ^previous_sname, [%{key: "PORT", base: 5001}]}

        # The window opens again with the new config, and its report stops the previous version
        assert_receive {:started, window_sname, [%{key: "PORT", base: 5000}]}, 1_000
        Engine.notify_application_running(window_sname)
        assert_receive {:stopped, ^previous_sname}, 1_000

        assert %{deployment_to_terminate: nil, available_ports: [%{key: "PORT", base: 5001}]} =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "Adding a replica to an idle rollout deploys it after the current instance" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, [_previous_sname], new_sname} = open_window(name, 1)
        Engine.notify_application_running(new_sname)

        assert %{current: 1, deployment_to_terminate: nil} = :sys.get_state(worker_pid)

        Engine.Worker.updated_state_values(name, %{replicas: 2})

        assert_receive {:started, added_sname, _ports}, 1_000
        Engine.notify_application_running(added_sname)

        assert %{
                 current: 1,
                 deployments: %{1 => %{sname: ^new_sname}, 2 => %{sname: ^added_sname}}
               } =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "Adding a replica keeps the window on its instance" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, [previous_sname], new_sname} = open_window(name, 1)

        # The previous version runs on the ports of instance 1 until the window closes
        assert %{deployment_to_terminate: %{ports: previous_ports}} = :sys.get_state(worker_pid)

        Engine.Worker.updated_state_values(name, %{replicas: 2})

        assert %{
                 current: 1,
                 deployments: %{1 => %{sname: ^new_sname}, 2 => %{sname: nil, ports: ports}},
                 deployment_to_terminate: %{sname: ^previous_sname}
               } = :sys.get_state(worker_pid)

        refute ports == previous_ports

        # The new instance is deployed once the window closes, on the ports it freed
        Engine.notify_application_running(new_sname)

        assert_receive {:stopped, ^previous_sname}, 1_000
        assert_receive {:started, added_sname, ^previous_ports}, 1_000

        assert %{current: 2, deployments: %{2 => %{sname: ^added_sname}}} =
                 :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "Removing the instance of the window stops the previous version too" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, snames, new_sname} = open_window(name, 2)
        [_first_sname, second_sname] = snames
        window_sname = move_window_to_instance_2(worker_pid, snames, new_sname)

        assert %{deployment_to_terminate: %{ports: previous_ports}} = :sys.get_state(worker_pid)

        Engine.Worker.updated_state_values(name, %{replicas: 1})

        assert %{
                 current: 1,
                 deployments: deployments,
                 deployment_to_terminate: nil,
                 available_ports: ^previous_ports
               } = :sys.get_state(worker_pid)

        assert [1] == Map.keys(deployments)
        assert_received {:stopped, ^window_sname}
        assert_received {:stopped, ^second_sname}
      end
    end

    @tag :capture_log
    test "Removing another instance keeps the window on its instance" do
      name = "myelixir"

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, snames, new_sname} = open_window(name, 3)
        [_first_sname, second_sname, third_sname] = snames
        window_sname = move_window_to_instance_2(worker_pid, snames, new_sname)

        Engine.Worker.updated_state_values(name, %{replicas: 2})

        assert %{
                 current: 2,
                 deployments: %{2 => %{sname: ^window_sname}},
                 deployment_to_terminate: %{sname: ^second_sname}
               } = :sys.get_state(worker_pid)

        assert_received {:stopped, ^third_sname}

        Engine.notify_application_running(window_sname)

        assert_receive {:stopped, ^second_sname}, 1_000
        assert %{current: 1, deployment_to_terminate: nil} = :sys.get_state(worker_pid)
      end
    end
  end

  # Each step of a rollout waits for schedule ticks, so a slow runner gets room
  @step_timeout 5_000

  describe "Every instance follows the target version" do
    # Installed replicas whose monitors already run, one per version given, the first one on top of
    # the history. Each deployment records its version for its sname and on top of the history
    defp stub_running_replicas(name, initial_versions) do
      test_pid = self()
      snames = for _version <- initial_versions, do: Catalog.create_sname(name)
      Enum.each(snames, &FixtureFiles.create_bin_files/1)
      versions = :ets.new(:versions, [:public])
      :ets.insert(versions, Enum.zip(snames, initial_versions))

      history =
        for {sname, version} <- Enum.zip(snames, initial_versions),
            do: %Catalog.Version{version: version, sname: sname}

      :ets.insert(versions, {:history, history})
      stub_full_deployments()

      Deployer.StatusMock
      |> expect(:list_installed_apps, fn _name -> snames end)
      |> stub(:history_version_list, fn _name, _options ->
        [{:history, history}] = :ets.lookup(versions, :history)
        history
      end)
      |> stub(:current_version, fn sname ->
        case :ets.lookup(versions, sname) do
          [{^sname, version}] -> version
          [] -> nil
        end
      end)
      |> stub(:set_current_version_map, fn sname, %{version: version}, _attrs ->
        [{:history, history}] = :ets.lookup(versions, :history)
        entry = %Catalog.Version{version: version, sname: sname}
        :ets.insert(versions, [{sname, version}, {:history, [entry | history]}])
        :ok
      end)
      |> stub(:current_version_map, fn sname ->
        [{^sname, version}] = :ets.lookup(versions, sname)
        %Catalog.Version{version: version, sname: sname}
      end)
      |> stub(:add_ghosted_version, fn version_map -> {:ok, [version_map]} end)

      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        if sname in snames do
          {:error, {:already_started, self()}}
        else
          send(test_pid, {:started, sname})
          {:ok, self()}
        end
      end)
      |> stub(:state, fn sname ->
        if sname in snames,
          do: %Deployer.Monitor{sname: sname, current_pid: self(), status: :running, ports: []},
          else: %Deployer.Monitor{}
      end)
      |> stub(:stop_service, fn _name, _sname -> :ok end)

      versions
    end

    defp start_replicas(name, deploy_rollback_timeout_ms \\ 60_000) do
      assert {:ok, worker_pid} =
               Engine.Worker.start_link(%Engine.Worker{
                 replicas: 3,
                 deploy_rollback_timeout_ms: deploy_rollback_timeout_ms,
                 deploy_schedule_interval_ms: 50,
                 name: name,
                 language: "elixir"
               })

      worker_pid
    end

    # Three replicas already run 1.0.0
    defp start_replicas_on_one_version(name, deploy_rollback_timeout_ms \\ 60_000) do
      versions = stub_running_replicas(name, List.duplicate("1.0.0", 3))
      worker_pid = start_replicas(name, deploy_rollback_timeout_ms)

      # The replicas already run, so the start up visits each one without a window
      await_state(worker_pid, fn state ->
        state.current == 1 and Enum.all?(state.deployments, fn {_i, d} -> d.state == :active end)
      end)

      {worker_pid, versions}
    end

    defp await_state(worker_pid, match?) do
      await_state(worker_pid, match?, System.monotonic_time(:millisecond) + @step_timeout)
    end

    defp await_state(worker_pid, match?, deadline) do
      state = :sys.get_state(worker_pid)

      cond do
        match?.(state) ->
          state

        System.monotonic_time(:millisecond) > deadline ->
          flunk("the worker state did not match: #{inspect(state)}")

        true ->
          Process.sleep(20)
          await_state(worker_pid, match?, deadline)
      end
    end

    defp all_on?(state, versions, version) do
      Enum.all?(state.deployments, fn {_instance, %{sname: sname}} ->
        :ets.lookup(versions, sname) == [{sname, version}]
      end)
    end

    defp go_back(:current_json, _name, set_version), do: set_version.("1.0.0")

    defp go_back(:pin, name, _set_version) do
      Catalog.config_update(name, %{
        Catalog.config(name)
        | mode: :manual,
          manual_version: %{version: "1.0.0", hash: "local", pre_commands: []}
      })
    end

    for go_back <- [:current_json, :pin] do
      @tag :capture_log
      test "With three replicas, an instance that took a version goes back with the target - #{go_back}" do
        name = "myelixir"
        set_version = switchable_version_map("1.0.0")

        with_mock System, [:passthrough],
          cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
          {worker_pid, versions} = start_replicas_on_one_version(name)

          set_version.("2.0.0")
          assert_receive {:started, first_sname}, @step_timeout
          Engine.notify_application_running(first_sname)
          assert_receive {:started, _second_sname}, @step_timeout

          # The target goes back to 1.0.0 in the window of instance 2, which then deploys 1.0.0
          go_back(unquote(go_back), name, set_version)
          assert_receive {:started, second_sname}, @step_timeout
          Engine.notify_application_running(second_sname)

          # Instance 1 runs 2.0.0, which is no longer the target
          assert_receive {:started, rollback_sname}, @step_timeout
          Engine.notify_application_running(rollback_sname)

          state = await_state(worker_pid, &(&1.current == 2))

          assert %{1 => %{sname: ^rollback_sname}, 2 => %{sname: ^second_sname}} =
                   state.deployments

          assert all_on?(state, versions, "1.0.0")
        end
      end
    end

    @tag :capture_log
    @tag :slow
    test "With three replicas, an instance on a version that instance 2 ghosted goes back to the others' version" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, versions} = start_replicas_on_one_version(name, 1_000)
        subscribe_to_deployment_rollback()

        set_version.("2.0.0")
        assert_receive {:started, first_sname}, @step_timeout
        Engine.notify_application_running(first_sname)

        # Instance 2 never reports running, so its window ghosts 2.0.0
        assert_receive {:started, _second_sname}, @step_timeout

        # current.json still names 2.0.0. Instance 1 leaves it for 1.0.0, which the others run
        assert_receive {:started, rollback_sname}, @step_timeout

        assert_receive {"deployment_rollback",
                        %{sname: ^first_sname, from_version: "2.0.0", to_version: "1.0.0"}},
                       @step_timeout

        Engine.notify_application_running(rollback_sname)

        state = await_state(worker_pid, &(&1.current == 2))
        assert %{1 => %{sname: ^rollback_sname}} = state.deployments
        assert [%{version: "2.0.0"}] = state.ghosted_version_list
        assert all_on?(state, versions, "1.0.0")

        # The ghosted target moves nothing else
        refute_receive {:started, _sname}, 300
        refute_received {"deployment_rollback", _payload}
      end
    end

    @tag :capture_log
    @tag :slow
    test "A fallback whose download fails once is reported once, when it starts" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, versions} = start_replicas_on_one_version(name, 1_000)
        subscribe_to_deployment_rollback()

        # The first download of the fallback version fails, the next one passes
        failed = :ets.new(:failed, [:public])

        stub(Deployer.ReleaseMock, :download_release, fn _name, version, _path ->
          if version == "1.0.0" and :ets.insert_new(failed, {:once}),
            do: {:error, :test},
            else: :ok
        end)

        set_version.("2.0.0")
        assert_receive {:started, first_sname}, @step_timeout
        Engine.notify_application_running(first_sname)
        assert_receive {:started, _second_sname}, @step_timeout

        assert_receive {:started, rollback_sname}, @step_timeout
        assert_receive {"deployment_rollback", %{sname: ^first_sname}}, @step_timeout
        Engine.notify_application_running(rollback_sname)

        state = await_state(worker_pid, &(&1.current == 2))
        assert all_on?(state, versions, "1.0.0")
        assert :ets.member(failed, :once)
        refute_received {"deployment_rollback", _payload}
      end
    end

    @tag :capture_log
    @tag :slow
    test "A fallback deploys fully, also when its release offers a hot upgrade" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, versions} = start_replicas_on_one_version(name, 1_000)

        # 1.0.0 could be a hot upgrade of 2.0.0, which a fallback does not take
        Deployer.HotUpgradeMock
        |> stub(:check, fn check ->
          deploy = if check.to_version == "1.0.0", do: :hot_upgrade, else: :full_deployment
          {:ok, %{check | deploy: deploy}}
        end)
        |> expect(:execute, 0, fn _execute -> :ok end)

        set_version.("2.0.0")
        assert_receive {:started, first_sname}, @step_timeout
        Engine.notify_application_running(first_sname)
        assert_receive {:started, _second_sname}, @step_timeout

        assert_receive {:started, rollback_sname}, @step_timeout
        Engine.notify_application_running(rollback_sname)

        state = await_state(worker_pid, &(&1.current == 2))
        assert %{1 => %{sname: ^rollback_sname}} = state.deployments
        assert all_on?(state, versions, "1.0.0")
      end
    end

    @tag :capture_log
    @tag :slow
    test "A restart in a fallback window keeps it a fallback, so its failure does not ghost it" do
      name = "myelixir"
      test_pid = self()
      switchable_version_map("2.0.0")

      [window, ghosted_node, second, third] =
        snames = for _ <- 1..4, do: Catalog.create_sname(name)

      Enum.each(snames, &FixtureFiles.create_bin_files/1)
      versions = :ets.new(:versions, [:public])

      :ets.insert(versions, [
        {window, "1.0.0"},
        {ghosted_node, "2.0.0"},
        {second, "1.0.0"},
        {third, "1.0.0"}
      ])

      stub_full_deployments()

      # DeployEx restarted while instance 1 fell back from 2.0.0, which this host ghosted, to 1.0.0
      Deployer.StatusMock
      |> stub(:ghosted_version_list, fn _name -> [%Catalog.Version{version: "2.0.0"}] end)
      |> expect(:list_installed_apps, fn _name -> snames end)
      |> stub(:history_version_list, fn _name, _options ->
        [
          %Catalog.Version{version: "1.0.0", sname: window, deployment: :full_deployment},
          %Catalog.Version{version: "2.0.0", sname: ghosted_node, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: second, deployment: :full_deployment},
          %Catalog.Version{version: "1.0.0", sname: third, deployment: :full_deployment}
        ]
      end)
      |> stub(:current_version, fn sname ->
        case :ets.lookup(versions, sname) do
          [{^sname, version}] -> version
          [] -> nil
        end
      end)
      |> stub(:set_current_version_map, fn sname, %{version: version}, _attrs ->
        :ets.insert(versions, {sname, version})
        :ok
      end)
      |> stub(:current_version_map, fn sname ->
        [{^sname, version}] = :ets.lookup(versions, sname)
        %Catalog.Version{version: version, sname: sname}
      end)
      |> expect(:add_ghosted_version, 0, fn version_map -> {:ok, [version_map]} end)

      # The monitors still run, and the fallback on instance 1 has not reported running yet
      Deployer.MonitorMock
      |> stub(:start_service, fn %{sname: sname} ->
        if sname in snames do
          {:error, {:already_started, self()}}
        else
          send(test_pid, {:started, sname})
          {:ok, self()}
        end
      end)
      |> stub(:state, fn
        ^window ->
          %Deployer.Monitor{sname: window, status: :starting, ports: []}

        sname ->
          %Deployer.Monitor{sname: sname, current_pid: self(), status: :running, ports: []}
      end)
      |> stub(:stop_service, fn _name, sname ->
        send(test_pid, {:stopped, sname})
        :ok
      end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        worker_pid = start_replicas(name, 1_000)

        assert %{1 => %{sname: ^window, fall_back?: true}} =
                 :sys.get_state(worker_pid).deployments

        # The reopened window fails, 1.0.0 is not ghosted, and instance 1 tries it again
        assert_receive {:stopped, ^window}, @step_timeout
        assert_receive {:started, retry_sname}, @step_timeout
        refute retry_sname in snames
        assert [%{version: "2.0.0"}] = :sys.get_state(worker_pid).ghosted_version_list
      end
    end

    @tag :capture_log
    @tag :slow
    test "A fallback that fails its window is not ghosted and is tried again" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, versions} = start_replicas_on_one_version(name, 1_000)
        subscribe_to_deployment_rollback()
        subscribe_to_deployment_complete()

        set_version.("2.0.0")
        assert_receive {:started, first_sname}, @step_timeout
        Engine.notify_application_running(first_sname)
        assert_receive {:started, _second_sname}, @step_timeout

        # The fallback of instance 1 never reports running, so its window fails as well
        assert_receive {:started, failed_sname}, @step_timeout
        assert_receive {"deployment_rollback", %{sname: ^first_sname}}, @step_timeout

        assert_receive {"deployment_complete",
                        %{sname: ^failed_sname, status: :error, version: "1.0.0"}},
                       @step_timeout

        # 1.0.0 stays usable, and instance 1 tries it again from the 2.0.0 node it still runs
        assert_receive {:started, retry_sname}, @step_timeout

        assert_receive {"deployment_rollback", %{sname: ^first_sname, to_version: "1.0.0"}},
                       @step_timeout

        Engine.notify_application_running(retry_sname)

        state = await_state(worker_pid, &(&1.current == 2))
        assert [%{version: "2.0.0"}] = state.ghosted_version_list
        assert all_on?(state, versions, "1.0.0")
      end
    end

    @tag :capture_log
    @tag :slow
    test "An added replica visited under a ghosted target takes the target when current.json changes" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, versions} = start_replicas_on_one_version(name, 1_000)

        # Instance 2 ghosts 2.0.0, and instance 1 goes back to 1.0.0
        set_version.("2.0.0")
        assert_receive {:started, first_sname}, @step_timeout
        Engine.notify_application_running(first_sname)
        assert_receive {:started, _second_sname}, @step_timeout
        assert_receive {:started, rollback_sname}, @step_timeout
        Engine.notify_application_running(rollback_sname)
        await_state(worker_pid, &(&1.current == 2))

        # The rollout visits each added instance with nothing to start, as the target is ghosted
        Engine.Worker.updated_state_values(name, %{replicas: 5})

        await_state(worker_pid, fn state ->
          state.deployments[4].state == :active and state.deployments[5].state == :active
        end)

        set_version.("1.0.0")

        for _deployment <- 1..2 do
          assert_receive {:started, sname}, @step_timeout
          Engine.notify_application_running(sname)
        end

        state = await_state(worker_pid, &all_on?(&1, versions, "1.0.0"))
        refute Enum.any?(state.deployments, fn {_instance, %{sname: sname}} -> is_nil(sname) end)
      end
    end

    @tag :capture_log
    test "With three replicas, a hot upgrade longer than a schedule tick reports each instance ready" do
      name = "myelixir"
      set_version = switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        {worker_pid, _versions} = start_replicas_on_one_version(name)

        Deployer.HotUpgradeMock
        |> stub(:check, fn check -> {:ok, %{check | deploy: :hot_upgrade}} end)
        |> stub(:execute, fn _execute ->
          # The relup takes longer than one schedule tick
          Process.sleep(120)
          :ok
        end)

        subscribe_to_application_ready()
        %{deployments: deployments} = :sys.get_state(worker_pid)
        set_version.("2.0.0")

        for instance <- 1..3, sname = deployments[instance].sname do
          assert_receive {"application_ready", %{sname: ^sname, version: "2.0.0"}},
                         @step_timeout
        end

        assert %{current: 1} = :sys.get_state(worker_pid)
      end
    end

    @tag :capture_log
    test "With three replicas, an engine worker restart on two versions fills the instance it leaves empty" do
      name = "myelixir"
      switchable_version_map("1.0.0")

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _source_path, "-C", _dest_path] -> {"", 0} end do
        # current.json went back to 1.0.0 after instance 1 took 2.0.0, and the monitors still run
        versions = stub_running_replicas(name, ["2.0.0", "1.0.0", "1.0.0"])
        worker_pid = start_replicas(name)

        # The start up keeps the empty instance waiting
        assert %{state: :init, sname: nil} = :sys.get_state(worker_pid).deployments[3]

        # The empty instance and instance 1 each get 1.0.0
        for _deployment <- 1..2 do
          assert_receive {:started, sname}, @step_timeout
          Engine.notify_application_running(sname)
        end

        state = await_state(worker_pid, &all_on?(&1, versions, "1.0.0"))
        refute Enum.any?(state.deployments, fn {_instance, %{sname: sname}} -> is_nil(sname) end)
      end
    end

    test "code_change gives each deployment of a state from an older version its version" do
      sname = Catalog.create_sname("myelixir")
      stub(Deployer.StatusMock, :current_version, fn ^sname -> "1.0.0" end)
      old_deployment = &Map.drop(%Engine.Deployment{sname: &1}, [:version, :fall_back?])

      old_state = %Engine.Worker{
        name: "myelixir",
        deployments: %{1 => old_deployment.(sname), 2 => old_deployment.(nil)},
        deployment_to_terminate: old_deployment.(sname)
      }

      assert {:ok, state} = Engine.Worker.code_change("0.10.0", old_state, [])

      assert %{1 => %{version: "1.0.0", fall_back?: false}, 2 => %{version: nil}} =
               state.deployments

      assert %{version: "1.0.0", fall_back?: false} = state.deployment_to_terminate
    end
  end

  # Monitor.Application answers a pre-commands request with a message to the caller, the
  # mock runs in the worker process, so self() is the worker
  defp reply_pre_commands(result) do
    ref = make_ref()
    send(self(), {:pre_commands_result, ref, result})
    {:ok, ref}
  end

  defp first_pre_commands_reply(:not_running), do: {:error, :not_running}

  # The monitor died between the lookup and the monitor call
  defp first_pre_commands_reply(:noproc) do
    {monitor, mref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^mref, :process, _pid, _reason} -> :ok)
    {:ok, Process.monitor(monitor)}
  end

  # A monitor that crashes during the run, for a reason that has nothing to do with the release
  defp first_pre_commands_reply(:crashed) do
    monitor = spawn(fn -> receive do: (:crash -> exit(:crashed)) end)
    ref = Process.monitor(monitor)
    send(self(), {:pre_commands_started, ref})
    send(monitor, :crash)
    {:ok, ref}
  end

  defp pre_commands_reply(:failed), do: reply_pre_commands({:error, :pre_commands})

  # The run started and never ends
  defp pre_commands_reply(:no_reply) do
    ref = make_ref()
    send(self(), {:pre_commands_started, ref})
    {:ok, ref}
  end
end
