defmodule Foundation.Language.Rust do
  @moduledoc """
  `Foundation.Language.Adapter` for Rust applications. A Rust release is a single
  statically (or dynamically, against the runner image's glibc) linked binary, the same
  shape as a Go one - unlike Python, there is no separate interpreter to find at run time,
  so `"start"` execs `executable_path` itself, in the foreground, with the application's
  own env, ports and PATH, and nothing else - no `RELEASE_NODE`/`RELEASE_COOKIE`, since
  there is no release or node to name.

  Unless the YAML sets `non_beam_distribution_env: true` for this application - then `RELEASE_NODE`
  and `RELEASE_COOKIE` are exported exactly as the Elixir, Erlang and Gleam adapters export
  them, as plain env vars the Rust binary can read if it wants to dial into DeployEx's own
  cluster on its own (e.g. with a crate implementing the distribution handshake). This is
  unrelated to `otp_distribution_supported?/0`, which stays `false`: DeployEx itself still
  never calls `:init.get_status/0` or RPCs into this process, it only hands the application
  the same two values a BEAM release would already have, in case the application chooses to
  use them for its own, unrelated connection to the cluster.

  The application is started in a process group of its own, from the root of its release,
  and what it starts is stopped with it and counted in its CPU and memory, see
  `Deployer.Monitor.Application` and `Deployer.Resources.OsProcess` - the same as Python
  and Go.

  A Rust app has `:http` or `:timeout` as its readiness, and `:http` as its liveness:
  there is no node for DeployEx to ask `:init.get_status/0` of. With no readiness section
  it is `:timeout`, and an `:otp` one is refused when the YAML is loaded, see
  `Foundation.Yaml`. `readiness_function_supported?/0` is `false` since a
  `readiness.function` needs the same OTP distribution a Rust process does not have.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Common, as: FoundationCommon
  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

  @impl true
  def start_command(
        %{non_beam_distribution_env: true, sname: sname} = state,
        executable_path,
        "start"
      ) do
    """
    #{Common.environment(state, [Common.release_cookie_export()])}
    #{FoundationCommon.release_node_env(sname)}
    exec "#{executable_path}"
    """
  end

  @impl true
  def start_command(state, executable_path, "start") do
    """
    #{Common.environment(state)}
    exec "#{executable_path}"
    """
  end

  # Any other command (a pre-command) is just an OS-level script, the same as Python and
  # Go, and gets the same RELEASE_COOKIE/RELEASE_NODE as "start" when non_beam_distribution_env
  # is set - a pre-command that dials into the cluster needs them too
  @impl true
  def start_command(
        %{non_beam_distribution_env: true, sname: sname} = state,
        _executable_path,
        command
      ) do
    """
    #{Common.environment(state, [Common.release_cookie_export()])}
    #{FoundationCommon.release_node_env(sname)}
    #{command}
    """
  end

  # Without non_beam_distribution_env, a pre-command has no OTP node to connect to either
  @impl true
  def start_command(state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{command}
    """
  end

  # A Rust process never answers :init.get_status/0 - it is not a BEAM node - so :otp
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

  # A Rust process never joins OTP distribution - there is no node to connect to
  @impl true
  def otp_distribution_supported?, do: false

  # start_command/3 reads non_beam_distribution_env to export RELEASE_COOKIE/RELEASE_NODE
  @impl true
  def non_beam_distribution_env_supported?, do: true

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
