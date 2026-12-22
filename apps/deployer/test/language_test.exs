defmodule Deployer.LanguageTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Deployer.Language

  test "resolves the three supported languages to their adapter" do
    assert Language.adapter_for("elixir") == Language.Elixir
    assert Language.adapter_for("erlang") == Language.Erlang
    assert Language.adapter_for("gleam") == Language.Gleam
  end

  test "a language outside that set resolves to Unsupported instead of raising" do
    assert Language.adapter_for("go") == Language.Unsupported
    assert Language.adapter_for(nil) == Language.Unsupported
  end

  test "Unsupported echoes a no-op and logs a warning instead of booting anything" do
    state = %Deployer.Monitor{sname: "myapp-abc123", language: "go"}

    assert capture_log(fn ->
             assert Language.Unsupported.start_command(state, "/bin/myapp", "start") =~
                      "echo \"Running not supported for language: go, sname: myapp-abc123, command: start\""
           end) =~ "Running not supported for language: go"
  end

  test "Unsupported runs a pre-command as a plain shell line instead of echoing a no-op" do
    state = %Deployer.Monitor{sname: "myapp-abc123", language: "go"}

    assert capture_log(fn ->
             script = Language.Unsupported.start_command(state, "/bin/myapp", "./migrate.sh")

             refute script =~ "not supported"
             assert script =~ "./migrate.sh"
           end) == ""
  end

  test "Unsupported never hot-upgrades and is only ready from the plain boot status" do
    refute Language.Unsupported.hot_upgrade_supported?()
    assert Language.Unsupported.ready_from_boot_status?({:started, :started})
    refute Language.Unsupported.ready_from_boot_status?({:starting, :started})
  end
end
