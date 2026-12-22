defmodule Deployer.Language.Common do
  @moduledoc """
  Shell-building helpers shared by every `Deployer.Language.Adapter` implementation's
  `start_command/3`.
  """

  require Logger

  alias Foundation.Common

  @doc """
  The lines every language's start script begins with: the limit of open files, DeployEx's
  own variables unset, the env and the ports of the application exported, and the PATH
  without DeployEx's release in it.

  `before_app_env` are lines that go right before the env of the application, for a value
  the application's own env may override, as the elixir adapter does with its cookie.
  """
  @spec environment(state :: map(), before_app_env :: [String.t()]) :: String.t()
  def environment(%{ports: ports, env: env}, before_app_env \\ []) do
    ports_env =
      ports
      |> ports_to_env()
      |> build_export_command()

    Enum.join(
      [
        limit_open_files(),
        "unset $(env | grep -E '^(RELEASE|DEPLOYEX)_' | awk -F'=' '{print $1}')",
        "unset BINDIR ELIXIR_ERL_OPTIONS ROOTDIR"
      ] ++
        before_app_env ++
        [
          build_export_command(env),
          ports_env,
          "export PATH=#{Common.remove_deployex_from_path()}"
        ],
      "\n"
    )
  end

  @doc """
  The export of the distribution cookie DeployEx runs with, so it can connect to the node.
  """
  @spec release_cookie_export() :: String.t()
  def release_cookie_export, do: "export RELEASE_COOKIE=#{Common.shell_quote(Common.cookie())}"

  @doc """
  The `erl` arguments for a TLS distribution, when DeployEx runs with one, or nothing.
  """
  @spec distribution_ssl_options() :: String.t()
  def distribution_ssl_options do
    if Common.mtls_certificate() do
      "-proto_dist inet_tls -ssl_dist_optfile /tmp/inet_tls.conf"
    else
      ""
    end
  end

  @doc """
  The no-op `start_command/3` fallback for a boot command no adapter knows how to run - only
  `"start"` on `Deployer.Language.Unsupported`, since DeployEx has no idea how to boot a release
  in a language it does not recognize. A pre-command uses `exec_pre_command/1` instead, even for
  `Unsupported`, since running a shell line needs no language-specific knowledge.
  """
  def command_not_supported(%{sname: sname, language: language}, command) do
    msg = "Running not supported for language: #{language}, sname: #{sname}, command: #{command}"

    Logger.warning(msg)
    "echo \"#{msg}\""
  end

  @doc """
  The shell script for a pre-command: just the command string, run as a plain shell line
  behind the open-files `ulimit` guard. Used by every adapter's `start_command/3` catch-all
  for any command other than `"start"` - an Elixir release has its own `bin/<app> eval ...`
  idiom instead, see `Deployer.Language.Elixir.start_command/3`.
  """
  def exec_pre_command(command) do
    """
    #{limit_open_files()}
    #{command}
    """
  end

  # The Erlang VM sizes its table of ports from the limit of open files, unless it is
  # started with +Q. Where that limit is about a billion, in a Kubernetes pod on containerd
  # or under a systemd unit with LimitNOFILE=infinity on a recent kernel, the VM of an
  # application that has no +Q asks for gigabytes when it boots, and is killed where
  # memory is limited. A limit above the cap is lowered to it for the application and what
  # it starts. One that is at or below it is kept, so a host as it was is not changed.
  @max_open_files 1_048_576

  defp limit_open_files do
    ~s(if [ "$\(ulimit -n\)" = "unlimited" ] || [ "$\(ulimit -n\)" -gt #{@max_open_files} ]; ) <>
      "then ulimit -n #{@max_open_files}; fi"
  end

  defp ports_to_env(ports), do: Enum.map(ports, fn port -> "#{port.key}=#{port.base}" end)

  defp build_export_command([]), do: ""

  # Quote each value, so spaces and shell characters reach the monitored app as written
  defp build_export_command(env_list) do
    Enum.reduce(env_list, "export ", fn env, acc ->
      acc <> "#{quote_env_value(env)} "
    end)
  end

  defp quote_env_value(env) do
    case String.split(env, "=", parts: 2) do
      [key, value] -> "#{key}=#{Common.shell_quote(value)}"
      [key] -> key
    end
  end
end
