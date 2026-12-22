defmodule Deployer.Language.Gleam do
  @moduledoc """
  `Deployer.Language.Adapter` for Gleam releases. Gleam has no hot-upgrade support today -
  `hot_upgrade_supported?/0` is `false`, so every deploy goes through `:full_deployment`.
  """
  @behaviour Deployer.Language.Adapter

  alias Deployer.Language.Common
  alias Foundation.Catalog
  alias Foundation.Common, as: FoundationCommon

  @impl true
  def start_command(%{sname: sname} = state, executable_path, "start") do
    %{name: name} = Catalog.node_info(sname)

    """
    #{Common.environment(state)}
    PACKAGE=#{name}
    BASE=#{executable_path}
    erl \
      -pa "$BASE"/*/ebin \
      -eval "$PACKAGE@@main:run($PACKAGE)" \
      -noshell \
      #{Common.distribution_ssl_options()} \
      #{FoundationCommon.erl_name_argument(sname)} \
      -setcookie #{FoundationCommon.shell_quote(FoundationCommon.cookie())}
    """
  end

  # Only "start" boots the release itself. Any other command (a pre-command) runs as a plain
  # shell line instead - a Gleam release has no `eval`-style entry point like Elixir's.
  @impl true
  def start_command(_state, _executable_path, command), do: Common.exec_pre_command(command)

  @impl true
  def ready_from_boot_status?(status), do: status in [{:started, :started}, {:starting, :started}]

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
