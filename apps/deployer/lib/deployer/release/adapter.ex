defmodule Deployer.Release.Adapter do
  @moduledoc """
  Behaviour that defines the release adapter callback
  """

  require Logger

  @callback download_version_map(String.t()) :: map() | nil
  @callback download_release(String.t(), String.t(), String.t()) :: :ok | {:error, any()}

  # The raw bytes of current.json and of its detached signature, used only when the
  # application has a release_public_key configured - download_version_map decodes the same
  # file, but signature verification needs the exact bytes that were signed, not a
  # re-encoding of the parsed map (key order is not guaranteed to round-trip).
  @callback download_current_json(String.t()) :: binary() | nil
  @callback download_current_json_signature(String.t()) :: binary() | nil

  @doc """
  Decodes the body of current.json that an unsigned (no release_public_key) adapter read.

  A torn or otherwise invalid write - any non-atomic save, or a read that lands mid upload on
  a storage backend without read-after-write consistency - is logged and treated the same way
  an unreadable file already is: no version available, not a crash. Without this, an invalid
  body raised out of the caller's scheduled tick, on every tick, for as long as the file
  stayed broken.
  """
  @spec decode_version_map(binary(), String.t()) :: map() | nil
  def decode_version_map(body, app_name) do
    case Jason.decode(body) do
      {:ok, map} ->
        map

      {:error, reason} ->
        Logger.error("Error decoding release version for #{app_name}, reason: #{inspect(reason)}")

        nil
    end
  end
end
