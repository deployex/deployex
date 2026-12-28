defmodule Foundation.LanguageTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Foundation.Language

  test "resolves the seven supported languages to their adapter" do
    assert Language.adapter_for("elixir") == Language.Elixir
    assert Language.adapter_for("erlang") == Language.Erlang
    assert Language.adapter_for("gleam") == Language.Gleam
    assert Language.adapter_for("python") == Language.Python
    assert Language.adapter_for("go") == Language.Go
    assert Language.adapter_for("rust") == Language.Rust
    assert Language.adapter_for("nodejs") == Language.Node
  end

  test "a language outside that set resolves to Unsupported instead of raising" do
    assert Language.adapter_for("zig") == Language.Unsupported
    assert Language.adapter_for(nil) == Language.Unsupported
  end

  test "supported?/1 is true for the seven languages only" do
    assert Enum.all?(
             ["elixir", "erlang", "gleam", "python", "go", "rust", "nodejs"],
             &Language.supported?/1
           )

    refute Language.supported?("zig")
    refute Language.supported?(nil)
  end

  test "Unsupported echoes a no-op and logs a warning instead of running anything" do
    state = %{sname: "myapp-abc123", language: "zig"}

    assert capture_log(fn ->
             assert Language.Unsupported.start_command(state, "/bin/myapp", "start") =~
                      "echo \"Running not supported for language: zig, sname: myapp-abc123, command: start\""
           end) =~ "Running not supported for language: zig"
  end

  test "Unsupported never hot-upgrades and is only ready from the plain boot status" do
    refute Language.Unsupported.hot_upgrade_supported?()
    assert Language.Unsupported.ready_from_boot_status?({:started, :started})
    refute Language.Unsupported.ready_from_boot_status?({:starting, :started})
  end
end
