defmodule Deployer.Release.LocalTest do
  use ExUnit.Case, async: false

  import Mox
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Fixture.Files, as: FixtureFiles
  alias Deployer.Release.Local
  alias Foundation.Fixture.Catalog, as: FixtureCatalog

  setup do
    FixtureCatalog.cleanup()
  end

  test "get_current_version_map/1 optional fields" do
    version_map = %{"hash" => "local", "version" => "1.0.0"}

    FixtureCatalog.create_current_json("testapp")

    assert version_map == Local.download_version_map("testapp")
  end

  test "get_current_version_map/1 for local [success]" do
    assert capture_log(fn ->
             Local.download_version_map("myphoenixapp")
           end) =~ "Error downloading release version for myphoenixapp, reason: {:error, :enoent}"
  end

  test "download_version_map/1 does not crash on a torn/invalid current.json" do
    bucket = Application.fetch_env!(:deployer, Deployer.Release)[:bucket]
    dir = "#{bucket}/versions/tornapp/local"
    File.mkdir_p!(dir)
    File.write!("#{dir}/current.json", ~s({"version":"0.6.9","hash":"local","pre_comm))

    assert capture_log(fn ->
             assert Local.download_version_map("tornapp") == nil
           end) =~ "Error decoding release version for tornapp, reason:"
  end

  test "download_release/2 success" do
    version = "5.0.0"
    name = "myelixir"
    {:ok, download_path} = Briefly.create()

    FixtureFiles.create_tar(name, version)

    assert :ok = Local.download_release(name, version, download_path)
  end

  test "download_release/2 error" do
    version = "5.0.0"
    name = "myelixir-missing"
    {:ok, download_path} = Briefly.create()

    assert {:error, :enoent} = Local.download_release(name, version, download_path)
  end

  test "download_current_json/1 success" do
    FixtureCatalog.create_current_json("testapp")

    assert Local.download_current_json("testapp") ==
             Jason.encode!(%{version: "1.0.0", hash: "local"})
  end

  test "download_current_json/1 error" do
    assert capture_log(fn ->
             assert Local.download_current_json("missingapp") == nil
           end) =~ "Error downloading current.json for missingapp, reason: {:error, :enoent}"
  end

  test "download_current_json_signature/1 success" do
    bucket = Application.fetch_env!(:deployer, Deployer.Release)[:bucket]
    dir = "#{bucket}/versions/testapp/local"
    File.mkdir_p!(dir)
    File.write!("#{dir}/current.json.sig", "a-signature")

    assert Local.download_current_json_signature("testapp") == "a-signature"
  end

  test "download_current_json_signature/1 error" do
    assert capture_log(fn ->
             assert Local.download_current_json_signature("missingapp") == nil
           end) =~ "Error downloading current.json.sig for missingapp, reason: {:error, :enoent}"
  end
end
