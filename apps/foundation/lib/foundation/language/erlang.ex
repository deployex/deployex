defmodule Foundation.Language.Erlang do
  @moduledoc """
  `Foundation.Language.Adapter` for Erlang releases.
  """
  @behaviour Foundation.Language.Adapter

  require Logger

  alias Foundation.Common, as: FoundationCommon
  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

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

  # Only "start" boots the release. Any other command (a pre-command) is just an OS-level
  # script - an erlang release has no `eval`-style entry point to run it through, unlike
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
  def ready_from_boot_status?(status), do: status == {:started, :started}

  @impl true
  def leftover_process_pattern(name, sname), do: Common.release_vm_pattern(name, sname)

  @impl true
  def shell_kind, do: :erlang_shell

  @impl true
  def readiness_function_supported?, do: false

  @impl true
  def otp_distribution_supported?, do: true

  # Erlang already joins OTP distribution on its own; non_beam_distribution_env is for a
  # language with no BEAM node of its own
  @impl true
  def non_beam_distribution_env_supported?, do: false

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
