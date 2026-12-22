defmodule Deployer.Language.Adapter do
  @moduledoc """
  The contract a monitored app's language implements: how to start it as an OS process, how
  to read its boot status, and the three hot-upgrade steps that differ by language.
  `Deployer.Language.adapter_for/1` resolves a `language` string, from the application's YAML
  config, to one of these.
  """

  alias Deployer.Monitor

  @doc """
  Builds the shell script that execs the release at `executable_path` with `command`.
  Only "start" boots a release - any other command (a pre-command, say) is not something
  every language's release runs itself, see `Deployer.Language.Common.command_not_supported/2`.
  """
  @callback start_command(
              state :: Monitor.t(),
              executable_path :: String.t(),
              command :: String.t()
            ) ::
              String.t()

  @doc """
  Whether an `:init.get_status/0` RPC result of `status` counts as booted, for the `:otp`
  readiness and liveness checks.
  """
  @callback ready_from_boot_status?(status :: {atom(), atom()}) :: boolean()

  @doc """
  Whether this language can ever hot-upgrade. `false` sends every deploy through
  `:full_deployment` instead, the same as a release with no `.appup`/`jellyfish.json`.
  """
  @callback hot_upgrade_supported?() :: boolean()

  @doc """
  Hook to rename or otherwise adjust a release's files at `path` before it is used - once
  while the new release is unpacked, and again, on the currently running release, right
  before `systools:make_relup` reads it.
  """
  @callback prepare_release_path(name :: String.t(), to_version :: String.t(), path :: String.t()) ::
              :ok

  @doc """
  Hook to run once a hot-upgraded release has been made permanent, in `current_path`.
  """
  @callback finalize_permanent_binary(
              name :: String.t(),
              to_version :: String.t(),
              current_path :: String.t()
            ) :: :ok
end
