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

  # Only "start" boots the release. Any other command (a pre-command) is just an OS-level
  # script - a gleam release has no `eval`-style entry point to run it through, unlike
  # Elixir's. It still gets the application's env, ports and PATH, the same as "start" does,
  # plus the node name and cookie: a script that migrates a database can end up connecting
  # to the release over distribution instead of duplicating its startup.
  @impl true
  def start_command(%{sname: sname} = state, _executable_path, command) do
    """
    #{Common.environment(state)}
    #{FoundationCommon.release_node_env(sname)}
    #{Common.release_cookie_export()}
    #{command}
    """
  end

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
  def otp_distribution_supported?, do: true

  # Gleam already joins OTP distribution on its own; non_beam_distribution_env is for a
  # language with no BEAM node of its own
  @impl true
  def non_beam_distribution_env_supported?, do: false

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
