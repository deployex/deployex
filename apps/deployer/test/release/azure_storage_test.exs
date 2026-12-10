defmodule Deployer.Release.AzureStorageTest do
  use ExUnit.Case, async: false

  import Mock
  import Mox
  import ExUnit.CaptureLog

  setup :set_mox_global
  setup :verify_on_exit!

  alias Deployer.Release.AzureStorage
  alias Foundation.Catalog

  setup do
    {:ok, key_path} = Briefly.create()
    File.write!(key_path, Base.encode64("test-account-key"))

    Application.put_env(:deployer, Deployer.Release.AzureStorage,
      account: "myaccount",
      account_key_path: key_path
    )

    on_exit(fn -> Application.delete_env(:deployer, Deployer.Release.AzureStorage) end)

    :ok
  end

  test "download_version_map/1 valid map" do
    version_map = %{"hash" => "test", "pre_commands" => [], "version" => "2.0.0"}

    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: Jason.encode!(version_map)}}
         end
       ]}
    ]) do
      assert version_map == AzureStorage.download_version_map("myphoenixapp")
    end
  end

  test "download_version_map/1 does not crash on a torn/invalid body" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: ~s({"version":"0.6.9","pre_comm)}}
         end
       ]}
    ]) do
      assert capture_log(fn ->
               assert AzureStorage.download_version_map("myphoenixapp") == nil
             end) =~ "Error decoding release version for myphoenixapp, reason:"
    end
  end

  test "download_version_map/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]}
    ]) do
      assert capture_log(fn ->
               AzureStorage.download_version_map("myphoenixapp")
             end) =~ "Error downloading release version for myphoenixapp, reason: {:error, 404}"
    end
  end

  test "download_release/3 success" do
    version = "5.0.0"
    name = "myelixir"
    {:ok, download_path} = Briefly.create()

    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 200, body: "a.txt"}} end
       ]}
    ]) do
      assert :ok = AzureStorage.download_release(name, version, download_path)
      assert File.read!(download_path) == "a.txt"
    end
  end

  test "signing raises a clear error when account_key_path cannot be read" do
    Application.put_env(:deployer, Deployer.Release.AzureStorage,
      account: "myaccount",
      account_key_path: "/nonexistent/account-key"
    )

    assert_raise RuntimeError, ~r/could not read account_key_path/, fn ->
      AzureStorage.download_version_map("myphoenixapp")
    end
  end

  test "signing raises a clear error when account_key_path is not configured" do
    Application.put_env(:deployer, Deployer.Release.AzureStorage, account: "myaccount")

    assert_raise RuntimeError, ~r/account_key_path is not configured/, fn ->
      AzureStorage.download_version_map("myphoenixapp")
    end
  end

  test "download_release/3 error" do
    version = "5.0.0"
    name = "myelixir"
    sname = Catalog.create_sname(name)
    new_path = Catalog.new_path(sname)

    Catalog.setup_new_node(sname)

    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module -> {:error, :invalid_data} end
       ]}
    ]) do
      assert {:error, :invalid_data} = AzureStorage.download_release(name, version, new_path)
    end
  end

  test "download_current_json/1 success" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: "current-json-bytes"}}
         end
       ]}
    ]) do
      assert AzureStorage.download_current_json("myphoenixapp") == "current-json-bytes"
    end
  end

  test "download_current_json/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]}
    ]) do
      assert capture_log(fn ->
               assert AzureStorage.download_current_json("myphoenixapp") == nil
             end) =~ "Error downloading current.json for myphoenixapp, reason: {:error, 404}"
    end
  end

  test "download_current_json_signature/1 success" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module ->
           {:ok, %Finch.Response{status: 200, body: "a-signature"}}
         end
       ]}
    ]) do
      assert AzureStorage.download_current_json_signature("myphoenixapp") == "a-signature"
    end
  end

  test "download_current_json_signature/1 error status" do
    with_mocks([
      {Finch, [],
       [
         build: fn :get, _url, _headers -> %{} end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 404, body: ""}} end
       ]}
    ]) do
      assert capture_log(fn ->
               assert AzureStorage.download_current_json_signature("myphoenixapp") == nil
             end) =~
               "Error downloading current.json.sig for myphoenixapp, reason: {:error, 404}"
    end
  end

  # Locks the Shared Key signature algorithm in place (see
  # https://learn.microsoft.com/rest/api/storageservices/authorize-with-shared-key) against a
  # fixed date, account, container and blob path, so a change to the canonicalization logic that
  # breaks real Azure authorization fails this test too, not just production.
  test "signs the request with the documented Shared Key StringToSign" do
    Application.put_env(:deployer, Deployer.Release,
      adapter: Deployer.ReleaseMock,
      bucket: "mycontainer"
    )

    on_exit(fn ->
      Application.put_env(:deployer, Deployer.Release,
        adapter: Deployer.ReleaseMock,
        bucket: "/tmp/bucket"
      )
    end)

    with_mocks([
      {DateTime, [:passthrough], [utc_now: fn -> ~U[2015-06-26 23:39:12Z] end]},
      {Finch, [],
       [
         build: fn :get, url, headers ->
           assert url ==
                    "https://myaccount.blob.core.windows.net/mycontainer/" <>
                      "versions/myphoenixapp/local/current.json"

           {"Authorization", auth} = List.keyfind(headers, "Authorization", 0)

           assert auth ==
                    "SharedKey myaccount:uqu1lhWWF/5FXwBwGR9+BsenFvFqgS9bjIDwmTTLzIc="

           %{}
         end,
         request: fn _data, _module -> {:ok, %Finch.Response{status: 200, body: "{}"}} end
       ]}
    ]) do
      AzureStorage.download_version_map("myphoenixapp")
    end
  end
end
