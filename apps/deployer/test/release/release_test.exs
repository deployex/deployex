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
    @checksum String.duplicate("ab", 32)

    setup do
      {public_key, private_key} = :crypto.generate_key(:eddsa, :ed25519)
      name = "myelixir"
      put_release_public_key(name, public_key)

      # A host that deployed nothing yet. The history is only read once the signature,
      # the application, the environment, the checksum and signed_at were accepted.
      stub(Deployer.StatusMock, :history_version_list, fn ^name, [] -> [] end)

      %{name: name, public_key: public_key, private_key: private_key}
    end

    # What a pipeline signs for this application on this host: the test environment is "local"
    defp signed_fields(fields \\ %{}) do
      Map.merge(
        %{
          "app" => "myelixir",
          "env" => "local",
          "version" => "1.0.0",
          "hash" => "local",
          "checksum" => @checksum,
          "signed_at" => 1_800_000_000
        },
        fields
      )
    end

    defp expect_current_json(name, raw, signature) do
      Deployer.ReleaseMock
      |> expect(:download_current_json, fn ^name -> raw end)
      |> expect(:download_current_json_signature, fn ^name -> signature end)
    end

    defp expect_signed(name, private_key, fields) do
      raw = Jason.encode!(fields)
      expect_current_json(name, raw, :crypto.sign(:eddsa, :none, raw, [private_key, :ed25519]))
    end

    defp refused(reason), do: %Release.Version{verification_error: reason}

    test "a validly signed current.json is trusted, with its checksum and the time it was signed",
         %{name: name, private_key: private_key} do
      expect_signed(name, private_key, signed_fields())

      assert %Release.Version{
               version: "1.0.0",
               hash: "local",
               checksum: @checksum,
               signed_at: 1_800_000_000,
               verification_error: nil
             } == Release.get_current_version_map(name)
    end

    test "a signature in base64 is the same signature", %{name: name, private_key: private_key} do
      raw = Jason.encode!(signed_fields())
      signature = :crypto.sign(:eddsa, :none, raw, [private_key, :ed25519])
      expect_current_json(name, raw, Base.encode64(signature) <> "\n")

      assert %Release.Version{version: "1.0.0", verification_error: nil} =
               Release.get_current_version_map(name)
    end

    test "a release signed with any key of the list is trusted", %{
      name: name,
      public_key: public_key
    } do
      {new_public_key, new_private_key} = :crypto.generate_key(:eddsa, :ed25519)
      put_release_public_key(name, [public_key, new_public_key])
      expect_signed(name, new_private_key, signed_fields())

      assert %Release.Version{version: "1.0.0", verification_error: nil} =
               Release.get_current_version_map(name)
    end

    test "a signature from a different key is refused, no version returned", %{name: name} do
      {_other_public, other_private} = :crypto.generate_key(:eddsa, :ed25519)
      expect_signed(name, other_private, signed_fields())

      assert refused(:signature_invalid) == Release.get_current_version_map(name)
    end

    test "a current.json edited after signing is refused", %{name: name, private_key: private_key} do
      signed = Jason.encode!(signed_fields())
      signature = :crypto.sign(:eddsa, :none, signed, [private_key, :ed25519])
      expect_current_json(name, Jason.encode!(signed_fields(%{"version" => "9.9.9"})), signature)

      assert refused(:signature_invalid) == Release.get_current_version_map(name)
    end

    test "a current.json that cannot be read is refused", %{name: name} do
      Deployer.ReleaseMock |> expect(:download_current_json, fn ^name -> nil end)

      assert refused(:current_json_not_found) == Release.get_current_version_map(name)
    end

    test "a missing signature file is refused", %{name: name} do
      expect_current_json(name, Jason.encode!(signed_fields()), nil)

      assert refused(:signature_not_found) == Release.get_current_version_map(name)
    end

    test "a signature file that is not a signature is refused", %{name: name} do
      expect_current_json(name, Jason.encode!(signed_fields()), "not a signature")

      assert refused(:signature_malformed) == Release.get_current_version_map(name)
    end

    test "a signed file that is not a JSON object is refused", %{
      name: name,
      private_key: private_key
    } do
      raw = "[1, 2, 3]"
      expect_current_json(name, raw, :crypto.sign(:eddsa, :none, raw, [private_key, :ed25519]))

      assert refused(:current_json_invalid) == Release.get_current_version_map(name)
    end

    test "a current.json signed for another application is refused", %{
      name: name,
      private_key: private_key
    } do
      expect_signed(name, private_key, signed_fields(%{"app" => "myumbrella"}))
      assert refused(:app_mismatch) == Release.get_current_version_map(name)

      expect_signed(name, private_key, Map.delete(signed_fields(), "app"))
      assert refused(:app_mismatch) == Release.get_current_version_map(name)
    end

    test "a current.json signed for another environment is refused", %{
      name: name,
      private_key: private_key
    } do
      expect_signed(name, private_key, signed_fields(%{"env" => "staging"}))
      assert refused(:env_mismatch) == Release.get_current_version_map(name)

      expect_signed(name, private_key, Map.delete(signed_fields(), "env"))
      assert refused(:env_mismatch) == Release.get_current_version_map(name)
    end

    test "a signed current.json without the checksum of the tarball is refused", %{
      name: name,
      private_key: private_key
    } do
      expect_signed(name, private_key, Map.delete(signed_fields(), "checksum"))
      assert refused(:checksum_missing) == Release.get_current_version_map(name)

      expect_signed(name, private_key, signed_fields(%{"checksum" => "deadbeef"}))
      assert refused(:checksum_missing) == Release.get_current_version_map(name)
    end

    test "a signed current.json that does not say when it was signed is refused", %{
      name: name,
      private_key: private_key
    } do
      expect_signed(name, private_key, Map.delete(signed_fields(), "signed_at"))
      assert refused(:signed_at_missing) == Release.get_current_version_map(name)

      expect_signed(name, private_key, signed_fields(%{"signed_at" => "2026-12-09"}))
      assert refused(:signed_at_missing) == Release.get_current_version_map(name)
    end

    test "a current.json signed before the release deployed last is a replay", %{
      name: name,
      private_key: private_key
    } do
      # The history of the host: the last release it deployed, and one from before the
      # application had a key, which says nothing of when it was signed
      stub(Deployer.StatusMock, :history_version_list, fn ^name, [] ->
        [
          %Catalog.Version{version: "2.0.0", checksum: @checksum, signed_at: 1_800_000_500},
          %Catalog.Version{version: "0.9.0"}
        ]
      end)

      expect_signed(name, private_key, signed_fields(%{"signed_at" => 1_800_000_499}))
      assert refused(:replayed) == Release.get_current_version_map(name)

      # The file that was deployed, read again at the next check, is not one
      expect_signed(
        name,
        private_key,
        signed_fields(%{"version" => "2.0.0", "signed_at" => 1_800_000_500})
      )

      assert %Release.Version{version: "2.0.0", verification_error: nil} =
               Release.get_current_version_map(name)

      # And an older version that the pipeline publishes again is signed now
      expect_signed(name, private_key, signed_fields(%{"signed_at" => 1_800_000_900}))

      assert %Release.Version{version: "1.0.0", verification_error: nil} =
               Release.get_current_version_map(name)
    end

    test "every reason has a message" do
      for reason <-
            ~w(current_json_not_found signature_not_found signature_malformed signature_invalid
               current_json_invalid app_mismatch env_mismatch checksum_missing signed_at_missing
               replayed manual_version_not_verified)a do
        assert Release.verification_error_message(reason) =~ ~r/\w+ \w+/
      end
    end

    test "manual mode deploys a version that was verified, with the checksum kept from then",
         %{name: name} do
      config = Catalog.config(name)

      Catalog.config_update(name, %{
        config
        | mode: :manual,
          manual_version: %Catalog.Version{
            version: "1.0.0",
            checksum: @checksum,
            signed_at: 1_800_000_000
          }
      })

      assert %Release.Version{version: "1.0.0", checksum: @checksum, verification_error: nil} =
               Release.get_current_version_map(name)
    end

    test "manual mode refuses a version deployed before its release was verified", %{name: name} do
      config = Catalog.config(name)

      Catalog.config_update(name, %{
        config
        | mode: :manual,
          manual_version: %Catalog.Version{version: "1.0.0"}
      })

      assert refused(:manual_version_not_verified) == Release.get_current_version_map(name)
    end
  end

  describe "get_current_version_map/1 without a release_public_key" do
    test "a checksum and a signed_at nobody verified are dropped, not just unused" do
      name = "myelixir"

      Deployer.ReleaseMock
      |> expect(:download_version_map, fn ^name ->
        %{"version" => "1.0.0", "checksum" => "whatever-an-attacker-put-here", "signed_at" => 1}
      end)

      assert %Release.Version{version: "1.0.0", checksum: nil, signed_at: nil} ==
               Release.get_current_version_map(name)
    end

    test "manual mode drops them too, from the record of the history as from a map" do
      name = "myelixir"
      config = Catalog.config(name)

      Catalog.config_update(name, %{
        config
        | mode: :manual,
          manual_version: %Catalog.Version{version: "1.0.0", checksum: "whatever", signed_at: 1}
      })

      assert %Release.Version{version: "1.0.0", checksum: nil, signed_at: nil} =
               Release.get_current_version_map(name)

      Catalog.config_update(name, %{
        config
        | mode: :manual,
          manual_version: %{"version" => "1.0.0", "checksum" => "whatever"}
      })

      assert %Release.Version{version: "1.0.0", checksum: nil} =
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
