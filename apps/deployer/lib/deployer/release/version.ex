defmodule Deployer.Release.Version do
  @moduledoc """
  Structure to handle the version structure
  """
  @typedoc """
  `hot_upgrade_config_change` is what the release asks for in `current.json`: `true` or `false`,
  or `nil` when it does not say, which is not asking.

  `checksum` is the sha256 of the release tarball, from `current.json`. It is only ever set
  when the application has a `release_public_key` and `current.json`'s signature verified -
  see `Deployer.Release`. It is `nil` for every application without one, exactly as before.
  """
  @type t :: %__MODULE__{
          version: String.t() | nil,
          hash: String.t() | nil,
          checksum: String.t() | nil,
          pre_commands: list(),
          hot_upgrade_config_change: boolean() | nil
        }

  @derive Jason.Encoder

  defstruct version: nil,
            hash: nil,
            checksum: nil,
            pre_commands: [],
            hot_upgrade_config_change: nil
end
