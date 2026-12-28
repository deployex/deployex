defmodule Foundation.Language.Node do
  @moduledoc """
  `Foundation.Language.Adapter` for Node.js applications. Node.js ships no BEAM release to
  boot, joins no OTP distribution, and has no hot-upgrade mechanism, so this adapter is
  narrower than Elixir/Erlang/Gleam's: `"start"` runs `executable_path` under the system
  `node`, with the application's own env, ports and PATH, and nothing else - no
  `RELEASE_NODE`/`RELEASE_COOKIE`, since there is no release or node to name.

  A release that needs packages brings them as `node_modules` at its root, installed for
  the target OS and architecture: its own `node_modules` is on `NODE_PATH` when it is there,
  the host's otherwise. The packages are then the ones of the release and not the ones of
  the host, and two versions of an application can need different ones.

  The application is started in a process group of its own, from the root of its release,
  and what it starts is stopped with it and counted in its CPU and memory, see
  `Deployer.Monitor.Application` and `Deployer.Resources.OsProcess` - the same as Python,
  Go and Rust.

  A Node.js app has `:http` or `:timeout` as its readiness, and `:http` as its liveness:
  there is no node for DeployEx to ask `:init.get_status/0` of. With no readiness section
  it is `:timeout`, and an `:otp` one is refused when the YAML is loaded, see
  `Foundation.Yaml`. `readiness_function_supported?/0` is `false` since a
  `readiness.function` needs the same OTP distribution a Node.js process does not have.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

  @impl true
  def start_command(state, executable_path, "start") do
    # bin/<name> is one level below the root of the release
    node_modules =
      executable_path |> Path.dirname() |> Path.dirname() |> Path.join("node_modules")

    """
    #{Common.environment(state)}
    if [ -d "#{node_modules}" ]; then
      export NODE_PATH="#{node_modules}"
    fi
    exec node "#{executable_path}"
    """
  end

  # Any other command (a pre-command) is just an OS-level script, the same as Python, Go
  # and Rust: a Node.js process has no OTP node for a pre-command to connect to either
  @impl true
  def start_command(state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{command}
    """
  end

  # A Node.js process never answers :init.get_status/0 - it is not a BEAM node - so :otp
  # readiness and liveness with no function: never pass for it, whatever status is asked
  @impl true
  def ready_from_boot_status?(_status), do: false

  # "start" execs node in place of the script, so the PID DeployEx started is the whole
  # application - the same reasoning as Foundation.Language.Python
  @impl true
  def leftover_process_pattern(_name, _sname), do: nil

  @impl true
  def shell_kind, do: nil

  @impl true
  def readiness_function_supported?, do: false

  # A Node.js process never joins OTP distribution - there is no node to connect to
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
