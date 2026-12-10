defmodule Deployer.Release.GcpStorage do
  @moduledoc """
    Release adapter used for handling GCP Storage files
  """

  @behaviour Deployer.Release.Adapter

  alias Deployer.Release.Adapter

  require Logger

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

  defp get(gcp_path) do
    url = "https://storage.googleapis.com/#{bucket()}/#{gcp_path}"

    :get
    |> Finch.build(url, headers(), [])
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

  defp headers do
    token = Goth.fetch!(Deployer.Goth)
    [{"Authorization", "Bearer #{token.token}"}]
  end

  defp bucket,
    do: Application.get_env(:deployer, Deployer.Release)[:bucket]
end
