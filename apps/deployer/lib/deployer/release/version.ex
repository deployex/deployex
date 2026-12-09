defmodule Deployer.Release.Version do
  @moduledoc """
  Structure to handle the version structure
  """
  @typedoc """
  `hot_upgrade_config_change` is what the release asks for in `current.json`: `true` or `false`,
  or `nil` when it does not say, which is not asking.

  `checksum` is the sha256 of the release tarball, and `signed_at` the time the release was
  signed, in seconds since 1970, both from `current.json`. They are only ever set when the
  application has a `release_public_key` and the signature of `current.json` verified, see
  `Deployer.Release`. They are `nil` for every application without one, exactly as before.

  `verification_error` is why a release was refused, and `nil` when none was. A refused
  release has no `version`, so the application goes on with the one it runs.
  """
  @type t :: %__MODULE__{
          version: String.t() | nil,
          hash: String.t() | nil,
          checksum: String.t() | nil,
          signed_at: integer() | nil,
          pre_commands: list(),
          hot_upgrade_config_change: boolean() | nil,
          verification_error: Deployer.Release.verification_error() | nil
        }

  @derive Jason.Encoder

  defstruct version: nil,
            hash: nil,
            checksum: nil,
            signed_at: nil,
            pre_commands: [],
            hot_upgrade_config_change: nil,
            verification_error: nil
end
