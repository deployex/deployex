defmodule Deployer.Release.AzureStorage do
  @moduledoc """
    Release adapter used for handling Azure Blob Storage files
  """

  @behaviour Deployer.Release.Adapter

  alias Deployer.Release.Adapter

  require Logger

  @api_version "2021-08-06"

  # GET has no body, so these are all empty in the StringToSign below. x-ms-date carries the
  # timestamp, so Date is empty too.
  @empty_canonicalized_headers [
    "Content-Encoding",
    "Content-Language",
    "Content-Length",
    "Content-MD5",
    "Content-Type",
    "Date",
    "If-Modified-Since",
    "If-Match",
    "If-None-Match",
    "If-Unmodified-Since",
    "Range"
  ]

  ### ==========================================================================
  ### Release Callbacks
  ### ==========================================================================

  @impl true
  def download_version_map(app_name) do
    path = "versions/#{app_name}/#{env()}/current.json"

    case get(path) do
      {:ok, %Finch.Response{body: body}} ->
        Adapter.decode_version_map(body, app_name)

      reason ->
        Logger.error(
          "Error downloading release version for #{app_name}, reason: #{inspect(reason)}"
        )

        nil
    end
  end

  @impl true
  def download_release(app_name, release_version, download_path) do
    path = "dist/#{app_name}/#{app_name}-#{release_version}.tar.gz"

    case get(path) do
      {:ok, %Finch.Response{body: body}} ->
        File.write(download_path, body)

      reason ->
        reason
    end
  end

  @impl true
  def download_current_json(app_name), do: read_sibling(app_name, "current.json")

  @impl true
  def download_current_json_signature(app_name),
    do: read_sibling(app_name, "current.json.sig")

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp read_sibling(app_name, file_name) do
    path = "versions/#{app_name}/#{env()}/#{file_name}"

    case get(path) do
      {:ok, %Finch.Response{body: body}} ->
        body

      reason ->
        Logger.error("Error downloading #{file_name} for #{app_name}, reason: #{inspect(reason)}")

        nil
    end
  end

  defp env, do: Application.get_env(:foundation, :env)

  # The blob path is also the CanonicalizedResource below, so both must stay in sync
  defp get(blob_path) do
    url = "https://#{account()}.blob.core.windows.net/#{container()}/#{blob_path}"

    :get
    |> Finch.build(url, headers(blob_path))
    |> Finch.request(Deployer.Finch)
    |> case do
      {:ok, %Finch.Response{status: status} = response} when status in 200..299 ->
        {:ok, response}

      {:ok, %Finch.Response{status: status}} ->
        {:error, status}

      error ->
        error
    end
  end

  defp headers(blob_path) do
    date = now_rfc1123()

    [
      {"x-ms-date", date},
      {"x-ms-version", @api_version},
      {"Authorization", authorization(blob_path, date)}
    ]
  end

  # https://learn.microsoft.com/rest/api/storageservices/authorize-with-shared-key
  defp authorization(blob_path, date) do
    "SharedKey #{account()}:#{sign(string_to_sign(blob_path, date))}"
  end

  defp string_to_sign(blob_path, date) do
    verb_and_empty_fields = ["GET" | List.duplicate("", length(@empty_canonicalized_headers))]

    Enum.join(verb_and_empty_fields, "\n") <>
      "\n" <> canonicalized_headers(date) <> canonicalized_resource(blob_path)
  end

  defp canonicalized_headers(date), do: "x-ms-date:#{date}\nx-ms-version:#{@api_version}\n"

  defp canonicalized_resource(blob_path), do: "/#{account()}/#{container()}/#{blob_path}"

  defp sign(string_to_sign) do
    account_key()
    |> Base.decode64!()
    |> then(&:crypto.mac(:hmac, :sha256, &1, string_to_sign))
    |> Base.encode64()
  end

  defp now_rfc1123, do: Calendar.strftime(DateTime.utc_now(), "%a, %d %b %Y %H:%M:%S GMT")

  defp account, do: config()[:account]

  defp account_key, do: config()[:account_key_path] |> read_account_key()

  defp read_account_key(nil),
    do: raise("Deployer.Release.AzureStorage: account_key_path is not configured")

  defp read_account_key(path) do
    case File.read(path) do
      {:ok, content} ->
        String.trim(content)

      {:error, reason} ->
        raise "Deployer.Release.AzureStorage: could not read account_key_path " <>
                "#{inspect(path)}, reason: #{inspect(reason)}"
    end
  end

  defp container, do: Application.get_env(:deployer, Deployer.Release)[:bucket]

  defp config, do: Application.get_env(:deployer, __MODULE__, [])
end
