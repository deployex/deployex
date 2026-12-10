defmodule Deployer.Release.Local do
  @moduledoc """
    Release adapter used for handling local files
  """

  @behaviour Deployer.Release.Adapter

  alias Deployer.Release.Adapter

  require Logger

  ### ==========================================================================
  ### Release Callbacks
  ### ==========================================================================

  @impl true
  def download_version_map(app_name) do
    file_path = "#{bucket()}/versions/#{app_name}/#{env()}/current.json"

    case File.read(file_path) do
      {:ok, data} ->
        Adapter.decode_version_map(data, app_name)

      reason ->
        Logger.error(
          "Error downloading release version for #{app_name}, reason: #{inspect(reason)}"
        )

        nil
    end
  end

  @impl true
  def download_release(app_name, release_version, download_path) do
    file_path = "#{bucket()}/dist/#{app_name}/#{app_name}-#{release_version}.tar.gz"

    File.cp(file_path, download_path)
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
    file_path = "#{bucket()}/versions/#{app_name}/#{env()}/#{file_name}"

    case File.read(file_path) do
      {:ok, data} ->
        data

      reason ->
        Logger.error("Error downloading #{file_name} for #{app_name}, reason: #{inspect(reason)}")

        nil
    end
  end

  defp env, do: Application.get_env(:foundation, :env)

  defp bucket, do: Application.get_env(:deployer, Deployer.Release)[:bucket]
end
