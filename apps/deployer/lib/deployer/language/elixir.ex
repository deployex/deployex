defmodule Deployer.Language.Elixir do
  @moduledoc """
  `Deployer.Language.Adapter` for Elixir releases.
  """
  @behaviour Deployer.Language.Adapter

  alias Deployer.Language.Common
  alias Foundation.Common, as: FoundationCommon

  @impl true
  def start_command(%{sname: sname, ports: ports, env: env}, executable_path, command) do
    path = FoundationCommon.remove_deployex_from_path()
    cookie = FoundationCommon.cookie()
    app_env = Common.build_export_command(env)

    ports_env =
      ports
      |> Common.ports_to_env()
      |> Common.build_export_command()

    # Set the distribution cookie, as the erlang and gleam adapters do. Without it the app
    # boots with its release default and DeployEx cannot connect over distribution when it
    # runs with a non-default cookie. It goes before app_env, so a RELEASE_COOKIE in the
    # app's env still wins.
    """
    #{Common.limit_open_files()}
    unset $(env | grep -E '^(RELEASE|DEPLOYEX)_' | awk -F'=' '{print $1}')
    unset BINDIR ELIXIR_ERL_OPTIONS ROOTDIR
    export RELEASE_COOKIE=#{FoundationCommon.shell_quote(cookie)}
    #{app_env}
    #{ports_env}
    export PATH=#{path}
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
