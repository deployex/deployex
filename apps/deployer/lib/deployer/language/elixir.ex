defmodule Deployer.Language.Elixir do
  @moduledoc """
  `Deployer.Language.Adapter` for Elixir releases.
  """
  @behaviour Deployer.Language.Adapter

  alias Deployer.Language.Common
  alias Foundation.Common, as: FoundationCommon

  # "start" boots the release; an "eval ..." pre-command runs through it too, the same way -
  # both need the release's own executable_path. Anything else is a plain script (a
  # pre-command with no eval-style entry point to go through), run as its own shell line.
  @impl true
  def start_command(state, executable_path, "start" = command),
    do: boot_script(state, executable_path, command)

  @impl true
  def start_command(state, executable_path, "eval " <> _ = command),
    do: boot_script(state, executable_path, command)

  @impl true
  def start_command(_state, _executable_path, command), do: Common.exec_pre_command(command)

  # The distribution cookie is set as the erlang and gleam adapters do. Without it the app
  # boots with its release default and DeployEx cannot connect over distribution when it
  # runs with a non-default cookie. It goes before the app's env, so a RELEASE_COOKIE in
  # there still wins.
  defp boot_script(%{sname: sname} = state, executable_path, command) do
    """
    #{Common.environment(state, [Common.release_cookie_export()])}
    #{FoundationCommon.release_node_env(sname)}
    #{executable_path} #{command}
    """
  end

  @impl true
  def ready_from_boot_status?(status), do: status == {:started, :started}

  @impl true
  def hot_upgrade_supported?, do: true

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
