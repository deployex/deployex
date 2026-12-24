defmodule Foundation.Language.Go do
  @moduledoc """
  `Foundation.Language.Adapter` for Go applications. A Go release is a single statically
  linked binary, built for the OS and architecture DeployEx runs on - unlike Python, there
  is no separate interpreter to find at run time, so `"start"` execs `executable_path`
  itself, in the foreground, with the application's own env, ports and PATH, and nothing
  else - no `RELEASE_NODE`/`RELEASE_COOKIE`, since there is no release or node to name.

  The application is started in a process group of its own, from the root of its release,
  and what it starts is stopped with it and counted in its CPU and memory, see
  `Deployer.Monitor.Application` and `Deployer.Resources.OsProcess` - the same as Python.

  A Go app has `:http` or `:timeout` as its readiness, and `:http` as its liveness: there
  is no node for DeployEx to ask `:init.get_status/0` of. With no readiness section it is
  `:timeout`, and an `:otp` one is refused when the YAML is loaded, see `Foundation.Yaml`.
  `readiness_function_supported?/0` is `false` since a `readiness.function` needs the same
  OTP distribution a Go process does not have.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

  @impl true
  def start_command(state, executable_path, "start") do
    """
    #{Common.environment(state)}
    exec "#{executable_path}"
    """
  end

  # Any other command (a pre-command) is just an OS-level script, the same as Python: a
  # Go process has no OTP node for it to connect to either
  @impl true
  def start_command(state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{command}
    """
  end

  # A Go process never answers :init.get_status/0 - it is not a BEAM node - so :otp
  # readiness and liveness with no function: never pass for it, whatever status is asked
  @impl true
  def ready_from_boot_status?(_status), do: false

  # "start" execs the binary itself, so the PID DeployEx started is the whole application
  @impl true
  def leftover_process_pattern(_name, _sname), do: nil

  @impl true
  def shell_kind, do: nil

  @impl true
  def readiness_function_supported?, do: false

  # A Go process never joins OTP distribution - there is no node to connect to
  @impl true
  def otp_distribution_supported?, do: false

  # start_command/3 does not read non_beam_distribution_env yet
  @impl true
  def non_beam_distribution_env_supported?, do: false

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
