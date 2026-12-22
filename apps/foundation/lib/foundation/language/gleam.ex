defmodule Foundation.Language.Gleam do
  @moduledoc """
  `Foundation.Language.Adapter` for Gleam releases. Gleam has no hot-upgrade support today -
  `hot_upgrade_supported?/0` is `false`, so every deploy goes through `:full_deployment`.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Catalog
  alias Foundation.Common, as: FoundationCommon
  alias Foundation.Language.Common

  # Not one file: the directory `gleam export erlang-shipment` writes, which erl is run on
  @impl true
  def executable_path(release_path, _name), do: "#{release_path}/erlang-shipment"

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

  # Only "start" is a release boot command - anything else (a pre-command, say) is not
  # something a gleam release runs itself.
  @impl true
  def start_command(state, _executable_path, command),
    do: Common.command_not_supported(state, command)

  @impl true
  def ready_from_boot_status?(status), do: status in [{:started, :started}, {:starting, :started}]

  # The same as for a release with its own ERTS, as it was before the adapters. A shipment
  # has none and runs the erl of the host, so this matches nothing for it
  @impl true
  def leftover_process_pattern(name, sname), do: Common.release_vm_pattern(name, sname)

  @impl true
  def shell_kind, do: :erlang_shell

  @impl true
  def readiness_function_supported?, do: false

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
