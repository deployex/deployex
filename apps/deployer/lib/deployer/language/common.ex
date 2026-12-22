defmodule Deployer.Language.Common do
  @moduledoc """
  Shell-building helpers shared by every `Deployer.Language.Adapter` implementation's
  `start_command/3`.
  """

  require Logger

  alias Foundation.Common

  @doc """
  The no-op `start_command/3` fallback for a command a language's release does not run,
  such as a pre-command for erlang or gleam, which only run "start" themselves - and for
  `Deployer.Language.Unsupported`, every command.
  """
  def command_not_supported(%{sname: sname, language: language}, command) do
    msg = "Running not supported for language: #{language}, sname: #{sname}, command: #{command}"

    Logger.warning(msg)
    "echo \"#{msg}\""
  end

  # The Erlang VM sizes its table of ports from the limit of open files, unless it is
  # started with +Q. Where that limit is about a billion, in a Kubernetes pod on containerd
  # or under a systemd unit with LimitNOFILE=infinity on a recent kernel, the VM of an
  # application that has no +Q asks for gigabytes when it boots, and is killed where
  # memory is limited. A limit above the cap is lowered to it for the application and what
  # it starts. One that is at or below it is kept, so a host as it was is not changed.
  @max_open_files 1_048_576

  @doc false
  def limit_open_files do
    ~s(if [ "$\(ulimit -n\)" = "unlimited" ] || [ "$\(ulimit -n\)" -gt #{@max_open_files} ]; ) <>
      "then ulimit -n #{@max_open_files}; fi"
  end

  @doc false
  def ports_to_env(ports), do: Enum.map(ports, fn port -> "#{port.key}=#{port.base}" end)

  @doc false
  def build_export_command([]), do: ""

  # Quote each value, so spaces and shell characters reach the monitored app as written
  def build_export_command(env_list) do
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
