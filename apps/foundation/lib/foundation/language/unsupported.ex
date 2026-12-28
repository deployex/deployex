defmodule Foundation.Language.Unsupported do
  @moduledoc """
  `Foundation.Language.Adapter` for any `language` string that isn't `"elixir"`, `"erlang"`,
  `"gleam"`, `"python"`, `"go"`, `"rust"` or `"nodejs"`. Config still loads for it, but `executable_path/2`
  is `nil`, so `Deployer.Monitor.Application` bails out before a full deployment ever starts
  an OS process for it. Any other command (a pre-command) still runs as a plain OS-level
  script, the same as Erlang and Gleam - but only on a hot upgrade, since `start_command/3`
  only logs a warning and echoes a no-op for `"start"`, and it never hot-upgrades.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Language.Common

  @impl true
  def executable_path(_release_path, _name), do: nil

  @impl true
  def start_command(state, _executable_path, "start" = command),
    do: Common.command_not_supported(state, command)

  @impl true
  def start_command(state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{command}
    """
  end

  @impl true
  def ready_from_boot_status?(status), do: status == {:started, :started}

  # Nothing was started but an echo, so nothing can be left
  @impl true
  def leftover_process_pattern(_name, _sname), do: nil

  @impl true
  def shell_kind, do: nil

  @impl true
  def readiness_function_supported?, do: false

  # DeployEx never started a release for this language, so there is no node to connect to
  @impl true
  def otp_distribution_supported?, do: false

  @impl true
  def non_beam_distribution_env_supported?, do: false

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
