defmodule Foundation.Language.Elixir do
  @moduledoc """
  `Foundation.Language.Adapter` for Elixir releases.
  """
  @behaviour Foundation.Language.Adapter

  alias Foundation.Common, as: FoundationCommon
  alias Foundation.Language.Common

  @impl true
  def executable_path(release_path, name), do: "#{release_path}/bin/#{name}"

  # "start" boots the release, and an "eval ..." pre-command runs through it too: both are
  # arguments of the release's own executable. Anything else is a script of the release,
  # run as it is written, from the root of the release.
  #
  # The three get the same environment. A script that migrates a database ends up running
  # the release itself, so it needs what the release needs: the env of the application from
  # the YAML, its ports, and DeployEx's own RELEASE_* and DEPLOYEX_* variables out of the
  # way, which would otherwise name DeployEx's release to the script of the application
  # and hand it DeployEx's secrets.
  @impl true
  def start_command(state, executable_path, "start" = command),
    do: script(state, "#{executable_path} #{command}")

  @impl true
  def start_command(state, executable_path, "eval " <> _ = command),
    do: script(state, "#{executable_path} #{command}")

  @impl true
  def start_command(state, _executable_path, command), do: script(state, command)

  # The distribution cookie is set as the erlang and gleam adapters do. Without it the app
  # boots with its release default and DeployEx cannot connect over distribution when it
  # runs with a non-default cookie. It goes before the app's env, so a RELEASE_COOKIE in
  # there still wins.
  defp script(%{sname: sname} = state, line) do
    """
    #{Common.environment(state, [Common.release_cookie_export()])}
    #{FoundationCommon.release_node_env(sname)}
    #{line}
    """
  end

  @impl true
  def ready_from_boot_status?(status), do: status == {:started, :started}

  @impl true
  def leftover_process_pattern(name, sname), do: Common.release_vm_pattern(name, sname)

  @impl true
  def shell_kind, do: :iex

  @impl true
  def readiness_function_supported?, do: true

  @impl true
  def otp_distribution_supported?, do: true

  # Elixir already joins OTP distribution on its own; non_beam_distribution_env is for a
  # language with no BEAM node of its own
  @impl true
  def non_beam_distribution_env_supported?, do: false

  @impl true
  def hot_upgrade_supported?, do: true

  @impl true
  def prepare_release_path(_name, _to_version, _path), do: :ok

  @impl true
  def finalize_permanent_binary(_name, _to_version, _current_path), do: :ok
end
