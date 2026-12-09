defmodule Foundation.Catalog.Version do
  @moduledoc """
  Structure to handle the application version
  """
  @typedoc """
  `hot_upgrade_config_change` records what the release asked for in `current.json`: `true`,
  `false`, or `nil` when it did not say. A record written by an older version has no such key.

  `from_version` is the version a hot upgrade started from, `nil` for a full deployment. With
  `version` it names the relup of that upgrade, see `Foundation.Catalog.relup/3`.

  `checksum` carries forward `Deployer.Release.Version.checksum`, so a version deployed once
  with a verified signature still has its tarball checked on a later fallback to it, and when
  it is pinned in manual mode. `signed_at` carries forward the time that release was signed:
  a `current.json` signed before the latest one in the history is a replay. A record written
  before these fields existed has no such keys, same as `hot_upgrade_config_change`.
  """
  @type t :: %__MODULE__{
          version: String.t() | nil,
          hash: String.t() | nil,
          checksum: String.t() | nil,
          signed_at: integer() | nil,
          pre_commands: list(),
          hot_upgrade_config_change: boolean() | nil,
          from_version: String.t() | nil,
          name: String.t(),
          sname: String.t(),
          deployment: :full_deployment | :hot_upgrade,
          inserted_at: NaiveDateTime.t() | nil
        }

  @derive Jason.Encoder

  defstruct version: nil,
            hash: nil,
            checksum: nil,
            signed_at: nil,
            pre_commands: [],
            hot_upgrade_config_change: nil,
            from_version: nil,
            name: "",
            sname: "",
            deployment: :full_deployment,
            inserted_at: nil
end
