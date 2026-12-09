defmodule Deployer.ReleaseTest do
  use ExUnit.Case, async: false

  import Mox
  import Mock
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Release
  alias Foundation.Catalog
  alias Foundation.Fixture.Catalog, as: FixtureCatalog

  alias Deployer.HotUpgrade

  setup do
    FixtureCatalog.cleanup()
    applications = Application.fetch_env!(:foundation, :applications)
    on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)
  end

  defp put_release_public_key(name, public_key) do
    applications = Application.fetch_env!(:foundation, :applications)

    Application.put_env(:foundation, :applications, [
      %{name: name, release_public_key: public_key} | applications
    ])
  end

  test "get_current_version_map/1 automatic mode" do
    Deployer.ReleaseMock
    |> expect(:download_version_map, fn _app_name ->
      %{"version" => "1.0.0", "hash" => "local"}
    end)

    assert %Release.Version{hash: "local", pre_commands: [], version: "1.0.0"} ==
             Release.get_current_version_map("myelixir")
  end

  test "get_current_version_map/1 reads hot_upgrade_config_change, true, false or unset" do
    for {current_json, expected} <- [
          {%{"version" => "1.0.0", "hash" => "local", "hot_upgrade_config_change" => true}, true},
          {%{"version" => "1.0.0", "hash" => "local", "hot_upgrade_config_change" => false},
           false},
          # A release that does not say is not asking
          {%{"version" => "1.0.0", "hash" => "local"}, nil},
          # Anything but true or false reads as unset
          {%{"version" => "1.0.0", "hash" => "local", "hot_upgrade_config_change" => "yes"}, nil}
        ] do
      Deployer.ReleaseMock
      |> expect(:download_version_map, fn _app_name -> current_json end)

      assert %Release.Version{version: "1.0.0", hot_upgrade_config_change: ^expected} =
               Release.get_current_version_map("myelixir")
    end
  end

  test "get_current_version_map/1 manual mode non-optional field" do
    name = "myelixir"
    config = Catalog.config(name)

    Catalog.config_update(name, %{
      config
      | mode: :manual,
        manual_version: %{"version" => "1.0.0", "hash" => "local"}
    })

    assert %Release.Version{hash: "local", pre_commands: [], version: "1.0.0"} ==
             Release.get_current_version_map(name)
  end

  test "get_current_version_map/1 manual mode" do
    name = "myelixir"

    expected_version = %Release.Version{
      hash: "local",
      pre_commands: ["cmd1"],
      version: "1.0.0"
    }

    config = Catalog.config(name)
    Catalog.config_update(name, %{config | mode: :manual, manual_version: expected_version})

    assert expected_version == Release.get_current_version_map(name)
  end

  describe "get_current_version_map/1 with release_public_key" do
    setup do
      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      %{public_key: public_key, private_key: private_key}
    end

    test "a validly signed current.json is trusted, checksum included", %{
      public_key: public_key,
      private_key: private_key
    } do
      name = "myelixir"
      put_release_public_key(name, public_key)

      raw =
        Jason.encode!(%{
          "version" => "1.0.0",
          "hash" => "local",
          "checksum" => "deadbeef"
        })

      signature = :crypto.sign(:eddsa, :none, raw, [private_key, :ed25519])

      Deployer.ReleaseMock
      |> expect(:download_current_json, fn ^name -> raw end)
      |> expect(:download_current_json_signature, fn ^name -> signature end)

      assert %Release.Version{version: "1.0.0", hash: "local", checksum: "deadbeef"} ==
               Release.get_current_version_map(name)
    end

    test "a signature from a different key is rejected, no version returned", %{
      public_key: public_key
    } do
      name = "myelixir"
      put_release_public_key(name, public_key)

      {_other_public, other_private} = :crypto.generate_key(:eddsa, :ed25519)
      raw = Jason.encode!(%{"version" => "1.0.0", "checksum" => "deadbeef"})
      signature = :crypto.sign(:eddsa, :none, raw, [other_private, :ed25519])

      Deployer.ReleaseMock
      |> expect(:download_current_json, fn ^name -> raw end)
      |> expect(:download_current_json_signature, fn ^name -> signature end)

      assert capture_log(fn ->
               assert %Release.Version{version: nil, checksum: nil} ==
                        Release.get_current_version_map(name)
             end) =~ "current.json signature verification failed for #{name}"
    end

    test "a current.json edited after signing is rejected", %{
      public_key: public_key,
      private_key: private_key
    } do
      name = "myelixir"
      put_release_public_key(name, public_key)

      signed = Jason.encode!(%{"version" => "1.0.0", "checksum" => "deadbeef"})
      signature = :crypto.sign(:eddsa, :none, signed, [private_key, :ed25519])
      tampered = Jason.encode!(%{"version" => "9.9.9", "checksum" => "deadbeef"})

      Deployer.ReleaseMock
      |> expect(:download_current_json, fn ^name -> tampered end)
      |> expect(:download_current_json_signature, fn ^name -> signature end)

      assert %Release.Version{version: nil} == Release.get_current_version_map(name)
    end

    test "a missing signature file is rejected", %{public_key: public_key} do
      name = "myelixir"
      put_release_public_key(name, public_key)

      Deployer.ReleaseMock
      |> expect(:download_current_json, fn ^name ->
        Jason.encode!(%{"version" => "1.0.0"})
      end)
      |> expect(:download_current_json_signature, fn ^name -> nil end)

      assert %Release.Version{version: nil} == Release.get_current_version_map(name)
    end

    test "no release_public_key configured: unauthenticated checksum is dropped, not just unused" do
      name = "myelixir"

      Deployer.ReleaseMock
      |> expect(:download_version_map, fn ^name ->
        %{"version" => "1.0.0", "checksum" => "whatever-an-attacker-put-here"}
      end)

      assert %Release.Version{version: "1.0.0", checksum: nil} ==
               Release.get_current_version_map(name)
    end

    test "manual mode never trusts a checksum either" do
      name = "myelixir"
      config = Catalog.config(name)

      Catalog.config_update(name, %{
        config
        | mode: :manual,
          manual_version: %{"version" => "1.0.0", "checksum" => "whatever"}
      })

      assert %Release.Version{version: "1.0.0", checksum: nil} ==
               Release.get_current_version_map(name)
    end
  end

  describe "download_and_unpack/1 with a checksum" do
    test "the downloaded tarball matching the checksum deploys" do
      name = "myelixir"
      sname = Catalog.create_sname(name)
      new_path = Catalog.new_path(sname)
      content = "pretend-this-is-a-tarball"
      checksum = Base.encode16(:crypto.hash(:sha256, content), case: :lower)

      release_info = %Release{
        new_sname: sname,
        new_sname_new_path: new_path,
        release_version: "2.0.0",
        checksum: checksum
      }

      Deployer.ReleaseMock
      |> expect(:download_release, fn _app_name, _release_version, download_path ->
        File.write!(download_path, content)
      end)

      Deployer.HotUpgradeMock
      |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

      with_mock System, [:passthrough],
        cmd: fn "tar", ["-x", "-f", _download_path, "-C", ^new_path] -> {"", 0} end do
        assert {:ok, :full_deployment} == Release.download_and_unpack(release_info)
      end
    end

    test "a downloaded tarball that does not match the checksum is rejected" do
      name = "myelixir"
      sname = Catalog.create_sname(name)
      new_path = Catalog.new_path(sname)

      release_info = %Release{
        new_sname: sname,
        new_sname_new_path: new_path,
        release_version: "2.0.0",
        checksum: Base.encode16(:crypto.hash(:sha256, "expected"), case: :lower)
      }

      Deployer.ReleaseMock
      |> expect(:download_release, fn _app_name, _release_version, download_path ->
        File.write!(download_path, "something-else-entirely")
      end)

      assert capture_log(fn ->
               assert {:error, :download_process_error} ==
                        Release.download_and_unpack(release_info)
             end) =~ "checksum_mismatch"
    end
  end

  test "download_and_unpack/1 - Startup - full deployment" do
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)

    release_version = "2.0.0"

    release_info = %Release{
      new_sname: sname,
      new_sname_new_path: new_path,
      current_version: nil,
      release_version: release_version
    }

    Deployer.ReleaseMock
    |> expect(:download_release, fn _app_name, ^release_version, _download_path -> :ok end)

    Deployer.HotUpgradeMock
    |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

    with_mock System, [:passthrough],
      cmd: fn "tar", ["-x", "-f", _download_path, "-C", ^new_path] -> {"", 0} end do
      assert {:ok, :full_deployment} == Release.download_and_unpack(release_info)
    end
  end

  test "download_and_unpack/1 - Empty new release - full deployment" do
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)
    current_path = Catalog.current_path(sname)

    current_version = "2.0.0"

    release_info = %Release{
      current_sname: sname,
      current_sname_current_path: current_path,
      current_sname_new_path: new_path,
      current_version: current_version,
      release_version: nil
    }

    Deployer.ReleaseMock
    |> expect(:download_release, fn _app_name, _release_version, _download_path -> :ok end)

    Deployer.HotUpgradeMock
    |> expect(:prepare_new_path, fn _name, _language, _to_version, _new_path -> :ok end)

    with_mock System, [:passthrough],
      cmd: fn "tar", ["-x", "-f", _download_path, "-C", _new_path] -> {"", 0} end do
      assert {:ok, :full_deployment} == Release.download_and_unpack(release_info)
    end
  end

  test "download_and_unpack/1 - Hot upgrade is detected" do
    name = "myelixir"
    sname_1 = Catalog.create_sname(name)
    new_path_1 = Catalog.new_path(sname_1)
    current_path_1 = Catalog.current_path(sname_1)
    sname_2 = Catalog.create_sname(name)
    new_path_2 = Catalog.new_path(sname_2)

    current_version = "1.0.0"
    release_version = "2.0.0"

    release_info = %Release{
      current_sname: sname_1,
      current_sname_current_path: current_path_1,
      current_sname_new_path: new_path_1,
      new_sname: sname_2,
      new_sname_new_path: new_path_2,
      current_version: current_version,
      release_version: release_version
    }

    Deployer.ReleaseMock
    |> expect(:download_release, fn _app_name, _release_version, _download_path -> :ok end)

    Deployer.HotUpgradeMock
    |> expect(:prepare_new_path, 2, fn _name, _language, _to_version, _new_path -> :ok end)
    |> expect(:check, fn %HotUpgrade.Check{
                           name: ^name,
                           language: "elixir",
                           download_path: _download_path,
                           current_path: ^current_path_1,
                           new_path: ^new_path_1,
                           from_version: ^current_version,
                           to_version: ^release_version
                         } = check ->
      {:ok, %{check | deploy: :hot_upgrade}}
    end)

    with_mock System, [:passthrough],
      cmd: fn "tar", ["-x", "-f", _download_path, "-C", _new_path] -> {"", 0} end do
      assert {:ok, :hot_upgrade} == Release.download_and_unpack(release_info)
    end
  end

  test "download_and_unpack/1 - Hot upgrade is not detected" do
    name = "myelixir"
    sname_1 = Catalog.create_sname(name)
    new_path_1 = Catalog.new_path(sname_1)
    current_path_1 = Catalog.current_path(sname_1)
    sname_2 = Catalog.create_sname(name)
    new_path_2 = Catalog.new_path(sname_2)

    current_version = "1.0.0"
    release_version = "2.0.0"

    release_info = %Release{
      current_sname: sname_1,
      current_sname_current_path: current_path_1,
      current_sname_new_path: new_path_1,
      new_sname: sname_2,
      new_sname_new_path: new_path_2,
      current_version: current_version,
      release_version: release_version
    }

    Deployer.ReleaseMock
    |> expect(:download_release, fn ^name, ^release_version, _download_path -> :ok end)

    Deployer.HotUpgradeMock
    |> expect(:prepare_new_path, 2, fn _name, _language, _to_version, _new_path -> :ok end)
    |> expect(:check, fn %HotUpgrade.Check{
                           name: ^name,
                           language: "elixir",
                           download_path: _download_path,
                           current_path: ^current_path_1,
                           new_path: ^new_path_1,
                           from_version: ^current_version,
                           to_version: ^release_version
                         } = check ->
      {:ok, %{check | deploy: :full_deployment}}
    end)

    with_mock System, [:passthrough],
      cmd: fn "tar", ["-x", "-f", _download_path, "-C", _new_path] -> {"", 0} end do
      assert {:ok, :full_deployment} == Release.download_and_unpack(release_info)
    end
  end
end
