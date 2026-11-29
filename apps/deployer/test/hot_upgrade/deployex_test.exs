defmodule Deployer.HotUpgrade.DeployexTest do
  use ExUnit.Case, async: false

  import Mox
  import Mock
  import ExUnit.CaptureLog

  alias Deployer.HotUpgrade.Application, as: HotUpgradeApp
  alias Deployer.HotUpgrade.Check
  alias Deployer.HotUpgrade.Deployex
  alias Deployer.HotUpgrade.Progress

  setup :set_mox_global
  setup :verify_on_exit!

  test "check/1 success" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end do
      assert {:ok, %Check{}} = Deployex.check("/tmp/deployex-1.0.0.tar.gz")
    end
  end

  describe "while a self-upgrade runs" do
    setup do
      put_progress_row(%Progress{
        sname: "deployex",
        state: :running,
        messages: ["Installing release"]
      })

      on_exit(fn -> put_progress_row(nil) end)
    end

    test "check/1 and execute/2 refuse before they extract the release" do
      log =
        capture_log(fn ->
          assert {:error, :in_progress} = Deployex.check("/tmp/deployex-1.0.0.tar.gz")

          assert {:error, :in_progress} =
                   Deployex.execute("/tmp/deployex-1.0.0.tar.gz", sync_execution: false)
        end)

      # Host.CommanderMock has no expectation, so an extraction would fail the test
      assert log =~ "Hot upgrade refused for deployex, a hot upgrade is in progress"
    end

    test "the server refuses a check that reached it, for example one queued behind the run" do
      log =
        capture_log(fn ->
          assert {:error, :in_progress} =
                   HotUpgradeApp.check(%Check{
                     name: "deployex",
                     sname: "deployex",
                     language: "elixir"
                   })
        end)

      assert log =~ "Hot upgrade refused for deployex, a hot upgrade is in progress"
    end
  end

  # Writes the DeployEx row of the progress table from inside the server, which owns it
  defp put_progress_row(progress) do
    :sys.replace_state(HotUpgradeApp, fn state ->
      if progress,
        do: :ets.insert(:deployer_hot_upgrade_progress, {"deployex", progress}),
        else: :ets.delete(:deployer_hot_upgrade_progress, "deployex")

      state
    end)
  end

  test "check/1 refuses a release built for a different OTP" do
    new_path = "/tmp/hotupgrade/deployex"
    on_exit(fn -> File.rm_rf(new_path) end)

    Host.CommanderMock
    |> expect(:run, fn _command, _options ->
      # stands in for the extraction. The release carries its own erts, which identifies
      # the OTP it was built for
      File.mkdir_p!("#{new_path}/erts-0.0.1")
      {:ok, []}
    end)

    log =
      capture_log(fn ->
        assert {:error, {:otp_mismatch, versions}} = Deployex.check("/tmp/deployex-1.0.0.tar.gz")

        assert versions.package_erts == "0.0.1"
        assert versions.running_erts == to_string(:erlang.system_info(:version))
        assert versions.running_otp == to_string(:erlang.system_info(:otp_release))
      end)

    assert log =~ "built for a different OTP"
  end

  test "check/1 accepts a release built for the same OTP" do
    new_path = "/tmp/hotupgrade/deployex"
    on_exit(fn -> File.rm_rf(new_path) end)

    Host.CommanderMock
    |> expect(:run, fn _command, _options ->
      File.mkdir_p!("#{new_path}/erts-#{:erlang.system_info(:version)}")
      {:ok, []}
    end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end do
      assert {:ok, %Check{}} = Deployex.check("/tmp/deployex-1.0.0.tar.gz")
    end
  end

  test "check/1 refuses a file that is not a deployex release" do
    # A monitored application's package uploaded by mistake. Nothing is extracted, the name
    # is rejected before anything runs
    log =
      capture_log(fn ->
        assert {:error, :invalid_release_file} = Deployex.check("/tmp/myumbrella-0.3.1.tar.gz")
      end)

    assert log =~ "is not a deployex release"
  end

  test "check/1 refuses a release file with no version" do
    log =
      capture_log(fn ->
        assert {:error, :invalid_release_file} = Deployex.check("/tmp/deployex-.tar.gz")
      end)

    assert log =~ "is not a deployex release"
  end

  test "execute/2 refuses a file that is not a deployex release" do
    assert capture_log(fn ->
             assert {:error, :invalid_release_file} =
                      Deployex.execute("/tmp/myumbrella-0.3.1.tar.gz", [])
           end) =~ "is not a deployex release"
  end

  test "check/1 fail to untar" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:error, ["invalid"]} end)

    assert capture_log(fn ->
             assert {:error, ["invalid"]} =
                      Deployex.check("/tmp/deployex-1.0.0.tar.gz")
           end) =~ "Hot upgrade not supported for this release"
  end

  @tag :capture_log
  test "check/1 invalid hotupgrade" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :full_deployment}} end do
      assert {:error, :full_deployment} =
               Deployex.check("/tmp/deployex-1.0.0.tar.gz")
    end
  end

  test "execute/1 success" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    test_pid = self()

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      execute: fn execute ->
        send(test_pid, {:executed, execute})
        :ok
      end do
      # the default is synchronous, so :ok really is the upgrade having finished
      assert capture_log(fn ->
               assert :ok = Deployex.execute("/tmp/deployex-1.0.0.tar.gz", [])
             end) =~ "Hot upgrade in deployex installed with success"

      # DeployexWeb serves digested assets, so every self-upgrade forces config_change/3,
      # which is what makes its endpoint reload the static manifest
      assert_received {:executed, %Deployer.HotUpgrade.Execute{config_change: true}}
    end
  end

  test "execute/1 asynchronous does not claim the upgrade succeeded" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      # a cast returns :ok as soon as the request is accepted, the upgrade has not run
      execute: fn _check -> :ok end do
      log =
        capture_log(fn ->
          assert :ok = Deployex.execute("/tmp/deployex-1.0.0.tar.gz", sync_execution: false)
        end)

      assert log =~ "started"
      assert log =~ "the outcome follows"
      refute log =~ "installed with success"
    end
  end

  test "execute/1 error" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      execute: fn _check -> {:error, :no_match_versions} end do
      assert capture_log(fn ->
               assert {:error, :no_match_versions} =
                        Deployex.execute("/tmp/deployex-1.0.0.tar.gz", [])
             end) =~ "reason: :no_match_versions"
    end
  end

  test "execute/1 hands an MFA to the after make permanent callback, not a function" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    test_pid = self()

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      execute: fn %{after_async_make_permanent: callback} ->
        send(test_pid, {:callback, callback})
        :ok
      end do
      assert capture_log(fn ->
               assert :ok = Deployex.execute("/tmp/deployex-1.0.0.tar.gz", [])
             end) =~ "installed with success"
    end

    # a captured function would be built by the code being replaced and would not survive
    # install_release, an MFA resolves to whatever is loaded when it runs
    assert_receive {:callback, callback}
    # The version it came from goes along, it names the relup kept for the upgrade
    current_version = to_string(Application.spec(:foundation, :vsn))
    assert {Deployex, :add_hot_upgrade_version, ["1.0.0", ^current_version]} = callback
    refute is_function(callback)
  end

  test "add_hot_upgrade_version/1 records the version as a hot upgrade" do
    # The call a version before this one built passes only the new version
    assert :ok = Deployex.add_hot_upgrade_version("1.2.3")

    assert %Foundation.Catalog.Version{
             version: "1.2.3",
             from_version: nil,
             deployment: :hot_upgrade
           } = Enum.at(Foundation.Catalog.versions("deployex", sname: "deployex"), 0)
  end

  test "add_hot_upgrade_version/2 records the version the upgrade came from" do
    assert :ok = Deployex.add_hot_upgrade_version("1.2.4", "1.2.3")

    assert %Foundation.Catalog.Version{
             version: "1.2.4",
             from_version: "1.2.3",
             deployment: :hot_upgrade
           } = Enum.at(Foundation.Catalog.versions("deployex", sname: "deployex"), 0)
  end

  test "execute/1 error before the release is installed says DeployEx keeps running" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      execute: fn _check -> {:error, {:not_installed, :make_relup}} end do
      log =
        capture_log(fn ->
          assert {:error, {:not_installed, :make_relup}} =
                   Deployex.execute("/tmp/deployex-1.0.0.tar.gz", [])
        end)

      # nothing was loaded, so the previous version really is the one still running
      current_version = to_string(Application.spec(:foundation, :vsn))
      assert log =~ "Nothing was installed"
      assert log =~ "is still running #{current_version}."
      assert log =~ "reason: :make_relup"
    end
  end

  test "execute/1 error after the release is installed does not claim the old version runs" do
    Host.CommanderMock
    |> expect(:run, fn _command, _options -> {:ok, []} end)

    with_mock HotUpgradeApp, [:passthrough],
      check: fn _check -> {:ok, %Check{deploy: :hot_upgrade}} end,
      execute: fn _check -> {:error, :make_permanent} end do
      log =
        capture_log(fn ->
          assert {:error, :make_permanent} = Deployex.execute("/tmp/deployex-1.0.0.tar.gz", [])
        end)

      # the new code is already loaded at this point, claiming otherwise would be wrong
      assert log =~ "was installed before it failed"
      assert log =~ "may already be running 1.0.0"
      refute log =~ "is still running"
    end
  end
end
