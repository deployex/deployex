defmodule Foundation.Language.Adapter do
  @moduledoc """
  The contract a monitored app's language implements: where the executable of its release
  is, how to start it as an OS process, how to read its boot status, what is left of it
  when it is asked to stop, which shell opens on it, and the three hot-upgrade steps that
  differ by language. `Foundation.Language.adapter_for/1` resolves a `language` string,
  from the application's YAML config, to one of these.

  It is in `foundation` so that every layer asks the same module: the catalog for a path,
  the YAML loader for what a language allows, the monitor to start and stop, and the
  dashboard for the shell.
  """

  @typedoc """
  What `start_command/3` reads of the state of the monitor of an instance.
  """
  @type start_state :: %{
          required(:sname) => String.t(),
          required(:language) => String.t() | nil,
          required(:ports) => [map()],
          required(:env) => [String.t()],
          optional(atom()) => any()
        }

  @doc """
  The executable of a release unpacked at `release_path`, for the application `name`, or
  `nil` for a language DeployEx has no way to run.
  """
  @callback executable_path(release_path :: String.t(), name :: String.t()) :: String.t() | nil

  @doc """
  Builds the shell script that runs for `command`. `"start"` boots the release at
  `executable_path`, in whatever way this language expects. Any other command (a
  pre-command) runs as a plain OS-level script instead, with the application's own
  environment, and ignores `executable_path` - only Elixir's `bin/<app> eval ...` idiom
  needs it, see `Foundation.Language.Elixir.start_command/3`.
  """
  @callback start_command(
              state :: start_state(),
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
  What `ps -ax` shows of the instance `sname` of `name` when its start script is gone and
  its VM is not: the monitor waits for it and kills what is left. `nil` for a language
  whose process is only the one DeployEx started, which needs no second look.
  """
  @callback leftover_process_pattern(name :: String.t(), sname :: String.t()) ::
              String.t() | nil

  @doc """
  The shell the dashboard opens on a running instance: IEx, the Erlang shell, or `nil`
  when the language has none.
  """
  @callback shell_kind() :: :iex | :erlang_shell | nil

  @doc """
  Whether a `readiness.function` of the YAML, an Elixir `Module.function/0`, can be called
  on a node of this language.
  """
  @callback readiness_function_supported?() :: boolean()

  @doc """
  Whether a running instance of this language is ever expected to join OTP distribution.
  `false` for a language with no BEAM node to speak of - DeployEx does not attempt to
  connect to it, and does not warn that it could not: there was never a node to reach.
  """
  @callback otp_distribution_supported?() :: boolean()

  @doc """
  Whether `start_command/3` reads a `non_beam_distribution_env: true` on the YAML and, when
  it is set, exports `RELEASE_COOKIE`/`RELEASE_NODE` for this language to join the cluster on
  its own terms. `false` for a language whose `start_command/3` ignores the flag either way:
  a BEAM one (already covered by `otp_distribution_supported?/0`), or a non-BEAM one that has
  not implemented it yet. `Foundation.Yaml` rejects the flag at load time unless this is `true`,
  so it is never silently accepted and then does nothing.
  """
  @callback non_beam_distribution_env_supported?() :: boolean()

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
