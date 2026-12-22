defmodule Deployer.Language.Unsupported do
  @moduledoc """
  `Deployer.Language.Adapter` for any `language` string that isn't `"elixir"`, `"erlang"` or
  `"gleam"`. Config still loads for it, and it still starts as a monitored OS process, but
  booting the release itself is not supported - `start_command/3` logs a warning and echoes
  a no-op for `"start"` instead of execing anything, and it never hot-upgrades. Any other
  command (a pre-command) still runs as a plain shell line, the same as Erlang and Gleam.
  """
  @behaviour Deployer.Language.Adapter

  alias Deployer.Language.Common

  @impl true
  def start_command(state, _executable_path, "start" = command),
    do: Common.command_not_supported(state, command)

  @impl true
  def start_command(_state, _executable_path, command), do: Common.exec_pre_command(command)

  @impl true
  def ready_from_boot_status?(status), do: status == {:started, :started}

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
