defmodule Deployer.Language.Erlang do
  @moduledoc """
  `Deployer.Language.Adapter` for Erlang releases.
  """
  @behaviour Deployer.Language.Adapter

  alias Deployer.Language.Common
  alias Foundation.Common, as: FoundationCommon

  @impl true
  def start_command(%{sname: sname, ports: ports, env: env}, executable_path, "start") do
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
    export RELX_REPLACE_OS_VARS=true
    #{FoundationCommon.release_node_env(sname)}
    export RELEASE_COOKIE=#{FoundationCommon.shell_quote(cookie)}
    export RELEASE_SSL_OPTIONS=\"#{ssl_options}\"
    #{executable_path} foreground
    """
  end

  # Only "start" is a release boot command - anything else (a pre-command, say) is not
  # something an erlang release runs itself.
  @impl true
  def start_command(state, _executable_path, command),
    do: Common.command_not_supported(state, command)

  @impl true
  def ready_from_boot_status?(status), do: status == {:started, :started}

  @impl true
  def hot_upgrade_supported?, do: true

  # The release already has its .appup and jellyfish.json in lib/<app>-<vsn>/ebin/, where
  # rebar3_jellyfish_plugin writes them at build time through a relx overlay. What is left
  # to do is to name the .rel file after the version, as release_handler expects - once on
  # the new release before it is used, and again on the currently running one before
  # systools:make_relup reads it.
  @impl true
  def prepare_release_path(name, to_version, path) do
    releases = "#{path}/releases"

    if File.exists?("#{releases}/#{name}.rel") do
      File.rename("#{releases}/#{name}.rel", "#{releases}/#{name}-#{to_version}.rel")
    end

    :ok
  end

  @impl true
  def finalize_permanent_binary(name, to_version, current_path) do
    File.cp!(
      "#{current_path}/bin/#{name}-#{to_version}",
      "#{current_path}/bin/#{name}"
    )

    :ok
  end
end
