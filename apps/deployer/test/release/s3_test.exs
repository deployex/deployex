defmodule Deployer.Release.S3Test do
  use ExUnit.Case, async: false

  import Mock
  import Mox
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Release.S3
  alias Foundation.Catalog

  test "get_current_version_map/1 valid map" do
    version_map = %{"hash" => "test", "pre_commands" => [], "version" => "2.0.0"}

    with_mock ExAws, [], request: fn _command -> {:ok, %{body: Jason.encode!(version_map)}} end do
      assert version_map == S3.download_version_map("myphoenixapp")
    end
  end

  test "download_version_map/1 does not crash on a torn/invalid body" do
    with_mock ExAws, [],
      request: fn _command -> {:ok, %{body: ~s({"version":"0.6.9","hash":"local","pre_comm)}} end do
      assert capture_log(fn ->
               assert S3.download_version_map("myphoenixapp") == nil
             end) =~ "Error decoding release version for myphoenixapp, reason:"
    end
  end

  test "get_current_version_map/1 empty map" do
    with_mock ExAws, [], request: fn _command -> {:error, :enoent} end do
      assert capture_log(fn ->
               S3.download_version_map("myphoenixapp")
             end) =~
               "Error downloading release version for myphoenixapp, reason: {:error, :enoent}"
    end
  end

  test "download_release/2 success" do
    version = "5.0.0"
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)
    source_path = "dist/#{name}/#{name}-#{version}.tar.gz"

    with_mocks([
      {System, [:passthrough],
       [cmd: fn "tar", ["-x", "-f", ^source_path, "-C", ^new_path] -> {"", 0} end]},
      {ExAws, [], [request: fn _command -> {:ok, :done} end]}
    ]) do
      assert :ok = S3.download_release(name, version, new_path)
    end
  end

  test "download_release/2 error" do
    version = "5.0.0"
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)
    source_path = "dist/#{name}/#{name}-#{version}.tar.gz"

    with_mocks([
      {System, [:passthrough],
       [cmd: fn "tar", ["-x", "-f", ^source_path, "-C", ^new_path] -> {"", 0} end]},
      {ExAws, [], [request: fn _command -> {:error, :invalid_data} end]}
    ]) do
      assert {:error, :invalid_data} = S3.download_release(name, version, new_path)
    end
  end

  test "download_current_json/1 success" do
    with_mock ExAws, [], request: fn _command -> {:ok, %{body: "current-json-bytes"}} end do
      assert S3.download_current_json("myphoenixapp") == "current-json-bytes"
    end
  end

  test "download_current_json/1 error" do
    with_mock ExAws, [], request: fn _command -> {:error, :enoent} end do
      assert capture_log(fn ->
               assert S3.download_current_json("myphoenixapp") == nil
             end) =~ "Error downloading current.json for myphoenixapp, reason: {:error, :enoent}"
    end
  end

  test "download_current_json_signature/1 success" do
    with_mock ExAws, [], request: fn _command -> {:ok, %{body: "a-signature"}} end do
      assert S3.download_current_json_signature("myphoenixapp") == "a-signature"
    end
  end

  test "download_current_json_signature/1 error" do
    with_mock ExAws, [], request: fn _command -> {:error, :enoent} end do
      assert capture_log(fn ->
               assert S3.download_current_json_signature("myphoenixapp") == nil
             end) =~
               "Error downloading current.json.sig for myphoenixapp, reason: {:error, :enoent}"
    end
  end
end
