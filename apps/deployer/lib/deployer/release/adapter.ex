defmodule Deployer.Release.Adapter do
  @moduledoc """
  Behaviour that defines the release adapter callback
  """

  @callback download_version_map(String.t()) :: map()
  @callback download_release(String.t(), String.t(), String.t()) :: :ok | {:error, any()}

  # The raw bytes of current.json and of its detached signature, used only when the
  # application has a release_public_key configured - download_version_map decodes the same
  # file, but signature verification needs the exact bytes that were signed, not a
  # re-encoding of the parsed map (key order is not guaranteed to round-trip).
  @callback download_current_json(String.t()) :: binary() | nil
  @callback download_current_json_signature(String.t()) :: binary() | nil
end
