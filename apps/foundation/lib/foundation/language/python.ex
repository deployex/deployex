defmodule Foundation.Language.Python do
  @moduledoc """
  `Foundation.Language.Adapter` for Python applications. Python ships no BEAM release to
  boot, joins no OTP distribution, and has no hot-upgrade mechanism, so this adapter is
  narrower than Elixir/Erlang/Gleam's: `"start"` runs `executable_path` under the system
  `python3 -u`, with the application's own env, ports and PATH, and nothing else - no
  `RELEASE_NODE`/`RELEASE_COOKIE`, since there is no release or node to name. `-u` is there
  so stdout reaches the log file and the dashboard's Logs page as the application writes
  it, not buffered behind a pipe the way a Python process defaults to.

  A release that needs packages brings a virtual environment with them, as `venv` at its
  root: its `venv/bin/python3` is run when it is there, and the `python3` of the host
  otherwise. The packages are then the ones of the release and not the ones of the host,
  and two versions of an application can need different ones.

  The application is started in a process group of its own, from the root of its release,
  and what it starts is stopped with it and counted in its CPU and memory, see
  `Deployer.Monitor.Application` and `Deployer.Resources.OsProcess`.

  A Python app has `:http` or `:timeout` as its readiness, and `:http` as its liveness:
  there is no node for DeployEx to ask `:init.get_status/0` of. With no readiness section
  it is `:timeout`, and an `:otp` one is refused when the YAML is loaded, see
  `Foundation.Yaml`. `readiness_function_supported?/0` is `false` since a
  `readiness.function` needs the same OTP distribution a Python process does not have.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

  @impl true
  def start_command(state, executable_path, "start") do
    # bin/<name> is one level below the root of the release
    venv_python =
      executable_path |> Path.dirname() |> Path.dirname() |> Path.join("venv/bin/python3")

    """
    #{Common.environment(state)}
    if [ -x "#{venv_python}" ]; then
      exec "#{venv_python}" -u "#{executable_path}"
    fi
    exec python3 -u "#{executable_path}"
    """
  end

  # Any other command (a pre-command) is just an OS-level script, the same as Erlang and
  # Gleam, but with no node name or cookie to export: a Python process has no OTP node for
  # a pre-command to connect to, unlike an Erlang or a Gleam release.
  @impl true
  def start_command(state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{command}
    """
  end

  # A Python process never answers :init.get_status/0 - it is not a BEAM node - so :otp
  # readiness and liveness with no function: never pass for it, whatever status is asked
  @impl true
  def ready_from_boot_status?(_status), do: false

  # "start" execs python3 in place of the script, so the PID DeployEx started is the whole
  # application - the same reasoning as Foundation.Language.Unsupported
  @impl true
  def leftover_process_pattern(_name, _sname), do: nil

  @impl true
  def shell_kind, do: nil

  @impl true
  def readiness_function_supported?, do: false

  # A Python process never joins OTP distribution - there is no node to connect to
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
