defmodule Deployer.Release.GcpStorageTest do
  use ExUnit.Case, async: false

  import Mock
  import Mox
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Release.GcpStorage
  alias Foundation.Catalog

  test "download_version_map/1 valid map" do
    version_map = %{"hash" => "test", "pre_commands" => [], "version" => "2.0.0"}

    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: Jason.encode!(version_map)}}
         end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert version_map == GcpStorage.download_version_map("myphoenixapp")
    end
  end

  test "download_version_map/1 does not crash on a torn/invalid body" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: ~s({"version":"0.6.9","pre_comm)}}
         end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert capture_log(fn ->
               assert GcpStorage.download_version_map("myphoenixapp") == nil
             end) =~ "Error decoding release version for myphoenixapp, reason:"
    end
  end

  test "download_version_map/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert capture_log(fn ->
               GcpStorage.download_version_map("myphoenixapp")
             end) =~ "Error downloading release version for myphoenixapp, reason: {:error, 404}"
    end
  end

  test "download_version_map/1 empty map" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:error, :enoent} end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert capture_log(fn ->
               GcpStorage.download_version_map("myphoenixapp")
             end) =~
               "Error downloading release version for myphoenixapp, reason: {:error, :enoent}"
    end
  end

  test "download_release/2 success" do
    version = "5.0.0"
    name = "myelixir"
    {:ok, download_path} = Briefly.create()

    with_mocks([
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]},
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 200, body: "a.txt"}} end
       ]}
    ]) do
      assert :ok = GcpStorage.download_release(name, version, download_path)
      assert File.read!(download_path) == "a.txt"
    end
  end

  test "download_release/2 error status" do
    version = "5.0.0"
    name = "myelixir"
    {:ok, download_path} = Briefly.create()

    with_mocks([
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]},
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 403, body: "<Error>AccessDenied</Error>"}}
         end
       ]}
    ]) do
      assert {:error, 403} = GcpStorage.download_release(name, version, download_path)
      assert File.read!(download_path) == ""
    end
  end

  test "download_release/2 error" do
    version = "5.0.0"
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)

    Catalog.setup_new_node(sname)

    with_mocks([
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]},
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:error, :invalid_data} end
       ]}
    ]) do
      assert {:error, :invalid_data} = GcpStorage.download_release(name, version, new_path)
    end
  end

  test "download_current_json/1 success" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: "current-json-bytes"}}
         end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert GcpStorage.download_current_json("myphoenixapp") == "current-json-bytes"
    end
  end

  test "download_current_json/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert capture_log(fn ->
               assert GcpStorage.download_current_json("myphoenixapp") == nil
             end) =~ "Error downloading current.json for myphoenixapp, reason: {:error, 404}"
    end
  end

  test "download_current_json_signature/1 success" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: "a-signature"}}
         end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert GcpStorage.download_current_json_signature("myphoenixapp") == "a-signature"
    end
  end

  test "download_current_json_signature/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _path, _headers, _options -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]},
      {Goth, [], [fetch!: fn _name -> %{token: "gcp-token"} end]}
    ]) do
      assert capture_log(fn ->
               assert GcpStorage.download_current_json_signature("myphoenixapp") == nil
             end) =~
               "Error downloading current.json.sig for myphoenixapp, reason: {:error, 404}"
    end
  end
end
