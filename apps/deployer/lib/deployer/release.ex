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

  @typedoc """
  Why the release of an application with a `release_public_key` was refused.
  """
  @type verification_error ::
          :current_json_not_found
          | :signature_not_found
          | :signature_malformed
          | :signature_invalid
          | :current_json_invalid
          | :app_mismatch
          | :env_mismatch
          | :checksum_missing
          | :signed_at_missing
          | :replayed
          | :manual_version_not_verified

  @doc """
  Retrieve the expected current version for the application.

  For an application with a `release_public_key`, a release that does not verify has no
  `version`, so the application goes on with the one it runs, and `verification_error` says
  why it was refused.
  """
  @spec get_current_version_map(app_name :: String.t()) :: Deployer.Release.Version.t()
  def get_current_version_map(app_name) do
    public_keys = release_public_keys(app_name)

    # Check if the manual or automatic mode is enabled
    {version_map, verification_error} =
      case Catalog.config(app_name) do
        %{mode: :automatic} -> automatic_version_map(app_name, public_keys)
        %{mode: :manual, manual_version: version} -> manual_version_map(version, public_keys)
      end

    version_map
    |> Common.cast_schema_fields(%Deployer.Release.Version{})
    |> only_boolean_config_change()
    |> Map.put(:verification_error, verification_error)
  end

  @doc """
  What a `verification_error` means, for the log and the notification.
  """
  @spec verification_error_message(verification_error()) :: String.t()
  def verification_error_message(:current_json_not_found), do: "current.json could not be read"

  def verification_error_message(:signature_not_found),
    do: "current.json.sig could not be read, the release is not signed"

  def verification_error_message(:signature_malformed),
    do: "current.json.sig is not an Ed25519 signature, 64 bytes or their base64"

  def verification_error_message(:signature_invalid),
    do: "current.json was not signed with a release_public_key of this application"

  def verification_error_message(:current_json_invalid), do: "current.json is not a JSON object"

  def verification_error_message(:app_mismatch),
    do: "current.json was signed for another application, its app is not this one"

  def verification_error_message(:env_mismatch),
    do: "current.json was signed for another environment, its env is not this one"

  def verification_error_message(:checksum_missing),
    do: "current.json has no checksum, the sha256 of the release tarball in hexadecimal"

  def verification_error_message(:signed_at_missing),
    do: "current.json has no signed_at, the time it was signed in seconds since 1970"

  def verification_error_message(:replayed),
    do: "current.json was signed before the release this host deployed last, it is a replay"

  def verification_error_message(:manual_version_not_verified),
    do: "the version pinned in manual mode was deployed before its release was verified"

  # No release_public_key for this application: today's behavior, unauthenticated current.json.
  defp automatic_version_map(app_name, nil),
    do: {app_name |> default().download_version_map() |> drop_unverified(), nil}

  defp automatic_version_map(app_name, public_keys) do
    case verified_version_map(app_name, public_keys) do
      {:ok, map} -> {map, nil}
      {:error, reason} -> {nil, reason}
    end
  end

  # A pinned version comes from the history this host keeps, not from the storage. With a
  # release_public_key it is deployed only when it was verified when it was first deployed,
  # which is when its checksum was kept: the tarball is downloaded again and checked against
  # it. One deployed before the key was set has none, and is refused.
  defp manual_version_map(version, nil), do: {drop_unverified(version), nil}
  defp manual_version_map(nil, _public_keys), do: {nil, nil}

  defp manual_version_map(version, _public_keys) do
    case Map.get(version, :checksum) || Map.get(version, "checksum") do
      checksum when is_binary(checksum) -> {version, nil}
      _none -> {nil, :manual_version_not_verified}
    end
  end

  # current.json and its detached signature must both be readable, and the signature must
  # verify against one of the keys of the application, before any field of current.json is
  # trusted. What is signed then has to be this release: for this application, for this
  # environment, with the checksum of its tarball, and not older than the last one deployed.
  # Any failure is the same as no version being available, the application keeps what it runs.
  defp verified_version_map(app_name, public_keys) do
    with {:ok, raw} <- read(default().download_current_json(app_name), :current_json_not_found),
         {:ok, signature} <-
           read(default().download_current_json_signature(app_name), :signature_not_found),
         {:ok, signature} <- decode_signature(signature),
         :ok <- verify_signature(raw, signature, public_keys),
         {:ok, map} <- decode_current_json(raw),
         :ok <- signed_for(map, "app", app_name, :app_mismatch),
         :ok <- signed_for(map, "env", Application.get_env(:foundation, :env), :env_mismatch),
         :ok <- signed_checksum(map),
         :ok <- signed_at(map),
         :ok <- not_replayed(app_name, map) do
      {:ok, map}
    end
  end

  defp read(content, _reason) when is_binary(content), do: {:ok, content}
  defp read(_content, reason), do: {:error, reason}

  # The 64 bytes openssl writes, or their base64, which is what cosign and most tools that
  # keep a signature in a text file write.
  defp decode_signature(<<signature::binary-size(64)>>), do: {:ok, signature}

  defp decode_signature(signature) do
    case signature |> String.trim() |> Base.decode64() do
      {:ok, <<decoded::binary-size(64)>>} -> {:ok, decoded}
      _other -> {:error, :signature_malformed}
    end
  end

  defp verify_signature(raw, signature, public_keys) do
    if Enum.any?(public_keys, &:crypto.verify(:eddsa, :none, raw, signature, [&1, :ed25519])) do
      :ok
    else
      {:error, :signature_invalid}
    end
  end

  defp decode_current_json(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = map} -> {:ok, map}
      _other -> {:error, :current_json_invalid}
    end
  end

  # A signature says who wrote the file, not where it belongs. Without these two fields a
  # current.json signed for staging verifies in production, and one application's verifies
  # for another that shares its key.
  defp signed_for(map, field, expected, reason) do
    if is_binary(expected) and Map.get(map, field) == expected, do: :ok, else: {:error, reason}
  end

  # With a key, the checksum is not optional: without it the signature covers the name of a
  # version and nothing of the tarball that is downloaded under that name.
  defp signed_checksum(%{"checksum" => checksum}) when is_binary(checksum) do
    if checksum =~ ~r/\A[0-9a-fA-F]{64}\z/, do: :ok, else: {:error, :checksum_missing}
  end

  defp signed_checksum(_map), do: {:error, :checksum_missing}

  defp signed_at(%{"signed_at" => signed_at}) when is_integer(signed_at) and signed_at > 0,
    do: :ok

  defp signed_at(_map), do: {:error, :signed_at_missing}

  # An old current.json and its signature verify for ever, so putting them back would take
  # the application to an old version, and run its pre_commands. The history this host keeps
  # says when the last release it deployed was signed, an older one is refused. The same file
  # read again has the same time, and is not one.
  defp not_replayed(app_name, %{"signed_at" => signed_at}) do
    latest =
      app_name
      |> Deployer.Status.history_version_list([])
      |> Enum.map(&Map.get(&1, :signed_at))
      |> Enum.filter(&is_integer/1)
      |> Enum.max(fn -> 0 end)

    if signed_at >= latest, do: :ok, else: {:error, :replayed}
  end

  # checksum and signed_at only ever mean something next to a signature that vouched for
  # them. An application with no release_public_key never had one checked, so what reaches
  # here under these names, by chance or forged, is dropped and not acted on.
  defp drop_unverified(nil), do: nil

  defp drop_unverified(%_{} = version) do
    Enum.reduce([:checksum, :signed_at], version, fn key, acc ->
      if Map.has_key?(acc, key), do: Map.put(acc, key, nil), else: acc
    end)
  end

  defp drop_unverified(map), do: Map.drop(map, ["checksum", "signed_at", :checksum, :signed_at])

  defp release_public_keys(app_name) do
    Enum.find_value(Catalog.applications(), fn
      %{name: ^app_name} = app ->
        app |> Map.get(:release_public_key) |> List.wrap() |> non_empty()

      _other ->
        nil
    end)
  end

  defp non_empty([]), do: nil
  defp non_empty(public_keys), do: public_keys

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

  # checksum is only ever set here when it was verified: by the signature of current.json,
  # or kept from the deployment that was (see drop_unverified/1 and manual_version_map/2).
  # nil is an application with no release_public_key, nothing to check the tarball against.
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
