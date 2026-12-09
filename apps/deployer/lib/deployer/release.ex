defmodule Deployer.Release do
  @moduledoc """
  This module will provide methods to retrieve the release information
  """
  require Logger

  alias Deployer.HotUpgrade
  alias Foundation.Catalog
  alias Foundation.Common

  @type t :: %__MODULE__{
          current_sname: String.t() | nil,
          current_sname_current_path: String.t() | nil,
          current_sname_new_path: String.t() | nil,
          new_sname: String.t() | nil,
          new_sname_new_path: String.t() | nil,
          current_version: String.t(),
          release_version: String.t(),
          checksum: String.t() | nil
        }

  defstruct current_sname: nil,
            current_sname_current_path: nil,
            current_sname_new_path: nil,
            new_sname: nil,
            new_sname_new_path: nil,
            current_version: "",
            release_version: "",
            checksum: nil

  ### ==========================================================================
  ### Callback function implementation
  ### ==========================================================================

  @doc """
  Retrieve the expected current version for the application
  """
  @spec get_current_version_map(app_name :: String.t()) :: Deployer.Release.Version.t()
  def get_current_version_map(app_name) do
    # Check if the manual or automatic mode is enabled
    case Catalog.config(app_name) do
      %{mode: :automatic} ->
        automatic_version_map(app_name)

      %{mode: :manual, manual_version: version} ->
        drop_unverified_checksum(version)
    end
    |> Common.cast_schema_fields(%Deployer.Release.Version{})
    |> only_boolean_config_change()
  end

  # No release_public_key for this application: today's behavior, unauthenticated current.json
  # - drop_unverified_checksum only runs here and for a manual override, never on a map that
  # already went through verified_version_map/2 and earned its checksum.
  defp automatic_version_map(app_name) do
    case release_public_key(app_name) do
      nil -> app_name |> default().download_version_map() |> drop_unverified_checksum()
      public_key -> verified_version_map(app_name, public_key)
    end
  end

  # current.json and its detached signature must both be readable, and the signature must
  # verify against the application's own pinned key, before any field in current.json -
  # version, pre_commands, hot_upgrade_config_change, checksum - is trusted. Any failure here
  # is the same as no version being available: the application keeps running what it has.
  defp verified_version_map(app_name, public_key) do
    with raw when is_binary(raw) <- default().download_current_json(app_name),
         signature when is_binary(signature) <-
           default().download_current_json_signature(app_name),
         true <- :crypto.verify(:eddsa, :none, raw, signature, [public_key, :ed25519]),
         {:ok, map} <- Jason.decode(raw) do
      map
    else
      _ ->
        Logger.error("current.json signature verification failed for #{app_name}")
        nil
    end
  end

  # checksum only ever means something next to a signature that vouched for it - an
  # application with no release_public_key, or a manually pinned version, never had one
  # checked, so any checksum key reaching here (coincidental or forged) is dropped rather
  # than acted on in download_and_unpack.
  defp drop_unverified_checksum(nil), do: nil
  defp drop_unverified_checksum(map), do: Map.delete(map, "checksum")

  defp release_public_key(app_name) do
    Enum.find_value(Catalog.applications(), fn
      %{name: ^app_name} = app -> Map.get(app, :release_public_key)
      _other -> nil
    end)
  end

  # current.json is written by hand or by a pipeline, anything but true or false reads as unset
  defp only_boolean_config_change(%{hot_upgrade_config_change: value} = release)
       when is_boolean(value) or is_nil(value),
       do: release

  defp only_boolean_config_change(release), do: %{release | hot_upgrade_config_change: nil}

  @doc """
  Download and unpack the application
  """
  @spec download_and_unpack(Deployer.Release.t()) ::
          {:ok, :full_deployment | :hot_upgrade} | {:error, any()}
  def download_and_unpack(%Deployer.Release{
        current_sname: current_sname,
        current_sname_current_path: current_sname_current_path,
        current_sname_new_path: current_sname_new_path,
        new_sname: new_sname,
        new_sname_new_path: new_sname_new_path,
        current_version: current_version,
        release_version: release_version,
        checksum: checksum
      }) do
    {:ok, download_path} = Briefly.create()

    with %{name: name, language: language} <- Catalog.node_info(current_sname || new_sname),
         :ok <- default().download_release(name, release_version, download_path),
         :ok <- verify_checksum(download_path, checksum),
         :ok <-
           provision_new_path(
             name,
             language,
             release_version,
             download_path,
             current_sname_new_path
           ),
         :ok <-
           provision_new_path(name, language, release_version, download_path, new_sname_new_path) do
      if is_nil(current_sname) or is_nil(new_sname) do
        {:ok, :full_deployment}
      else
        {:ok, %HotUpgrade.Check{deploy: deploy}} =
          %HotUpgrade.Check{
            sname: current_sname,
            name: name,
            language: language,
            download_path: download_path,
            current_path: current_sname_current_path,
            new_path: current_sname_new_path,
            from_version: current_version,
            to_version: release_version
          }
          |> HotUpgrade.check()

        {:ok, deploy}
      end
    else
      reason ->
        Logger.error(
          "Download and unpack error: #{inspect(reason)} current_sname: #{current_sname} new_sname: #{new_sname}"
        )

        {:error, :download_process_error}
    end
  after
    Briefly.cleanup()
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp default, do: Application.fetch_env!(:deployer, __MODULE__)[:adapter]

  # checksum is only ever set here when current.json's signature already verified it (see
  # drop_unverified_checksum/1), so nil means: no release_public_key, or a manually pinned
  # version - today's behavior, nothing to check against the downloaded tarball.
  defp verify_checksum(_download_path, nil), do: :ok

  defp verify_checksum(download_path, checksum) do
    actual =
      download_path
      |> File.stream!(2048)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    if actual == String.downcase(checksum) do
      :ok
    else
      {:error, :checksum_mismatch}
    end
  end

  defp provision_new_path(name, _language, _release_version, _download_path, new_path)
       when is_nil(name) or is_nil(new_path) do
    :ok
  end

  defp provision_new_path(name, language, release_version, download_path, new_path) do
    # Prepare new folder to receive the release binaries
    File.rm_rf(new_path)
    File.mkdir_p(new_path)

    with {"", 0} <- System.cmd("tar", ["-x", "-f", download_path, "-C", new_path]),
         :ok <- HotUpgrade.prepare_new_path(name, language, release_version, new_path) do
      :ok
    else
      _ -> {:error, :untar}
    end
  end
end
