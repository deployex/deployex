defmodule Deployer.Release.AdapterTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Deployer.Release.Adapter

  test "decode_version_map/2 decodes a valid JSON body" do
    assert Adapter.decode_version_map(~s({"version":"1.0.0","hash":"local"}), "myapp") ==
             %{"version" => "1.0.0", "hash" => "local"}
  end

  test "decode_version_map/2 logs and returns nil for a torn/invalid JSON body" do
    assert capture_log(fn ->
             assert Adapter.decode_version_map(~s({"version":"1.0.0","pre_comm), "myapp") == nil
           end) =~ "Error decoding release version for myapp, reason:"
  end
end
