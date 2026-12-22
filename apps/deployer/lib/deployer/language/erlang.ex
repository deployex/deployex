defmodule Deployer.Language.Erlang do
  @moduledoc """
  `Deployer.Language.Adapter` for Erlang releases.
  """
  @behaviour Deployer.Language.Adapter

  require Logger

  alias Deployer.Language.Common
  alias Foundation.Common, as: FoundationCommon

  @impl true
  def start_command(%{sname: sname} = state, executable_path, "start") do
    """
    #{Common.environment(state)}
    export RELX_REPLACE_OS_VARS=true
    #{FoundationCommon.release_node_env(sname)}
    #{Common.release_cookie_export()}
    export RELEASE_SSL_OPTIONS=\"#{Common.distribution_ssl_options()}\"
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
    from = "#{path}/releases/#{name}.rel"
    to = "#{path}/releases/#{name}-#{to_version}.rel"

    # It never stops the upgrade by itself: without the renamed file the release handler
    # fails on the step that reads it, and this line says why
    with true <- File.exists?(from),
         {:error, reason} <- File.rename(from, to) do
      Logger.error("Could not rename #{from} to #{to}, reason: #{inspect(reason)}")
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
