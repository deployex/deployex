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
  def start_command(%{sname: sname, ports: ports, env: env}, executable_path, "start") do
    %{name: name} = Catalog.node_info(sname)
    path = FoundationCommon.remove_deployex_from_path()
    cookie = FoundationCommon.cookie()
    app_env = Common.build_export_command(env)

    ports_env =
      ports
      |> Common.ports_to_env()
      |> Common.build_export_command()

    ssl_options =
      if FoundationCommon.mtls_certificate() do
        "-proto_dist inet_tls -ssl_dist_optfile /tmp/inet_tls.conf"
      else
        ""
      end

    """
    #{Common.limit_open_files()}
    unset $(env | grep -E '^(RELEASE|DEPLOYEX)_' | awk -F'=' '{print $1}')
    unset BINDIR ELIXIR_ERL_OPTIONS ROOTDIR
    #{app_env}
    #{ports_env}
    export PATH=#{path}
    PACKAGE=#{name}
    BASE=#{executable_path}
    erl \
      -pa "$BASE"/*/ebin \
      -eval "$PACKAGE@@main:run($PACKAGE)" \
      -noshell \
      #{ssl_options} \
      #{FoundationCommon.erl_name_argument(sname)} \
      -setcookie #{FoundationCommon.shell_quote(cookie)}
    """
  end

  # Only "start" is a release boot command - anything else (a pre-command, say) is not
  # something a gleam release runs itself.
  @impl true
  def start_command(state, _executable_path, command),
    do: Common.command_not_supported(state, command)

  @impl true
  def ready_from_boot_status?(status), do: status in [{:started, :started}, {:starting, :started}]

  @impl true
  def hot_upgrade_supported?, do: false

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
