defmodule Deployer.HotUpgrade.Appup do
  @moduledoc """
  The appup and jellyfish metadata of every application a hot upgrade replaces, kept with the
  version history so what code actually shipped can be seen after the release directories are
  gone.

  Which applications these are comes from the relup itself (its `load_object_code`
  instructions, see `Deployer.HotUpgrade.Relup.summary/1`), not from a glob over every
  `jellyfish.json` under `lib/`: an application whose version did not change keeps the
  `jellyfish.json` of an earlier upgrade on disk, and a dependency's own version rarely matches
  the release's `to_version`, so neither name nor presence alone says whether this upgrade
  touched it.
  """

  alias Deployer.HotUpgrade.Execute
  alias Deployer.HotUpgrade.Jellyfish
  alias Deployer.HotUpgrade.Relup
  alias Foundation.Catalog

  require Logger

  @doc """
  Keeps the appup and jellyfish.json of every application this upgrade replaces the code of,
  as they are on disk right before the relup built from them is installed.

  It never fails the upgrade: an appup that cannot be read or kept is logged and skipped.
  """
  @spec save(Execute.t()) :: :ok
  def save(%Execute{name: name, current_path: current_path} = data)
      when is_binary(name) and is_binary(current_path) do
    from_version = to_string(data.from_version)
    to_version = to_string(data.to_version)
    relup_path = "#{current_path}/releases/#{to_version}/relup"

    with {:ok, [{_to_vsn, up, _down}]} <- :file.consult(relup_path),
         {:ok, script} <- script_from(up, from_version) do
      apps =
        script
        |> Relup.summary()
        |> Map.fetch!(:applications)
        |> Enum.map(fn {app, vsn} -> app_entry(current_path, app, vsn) end)
        |> Enum.filter(& &1)

      keep(name, from_version, to_version, apps)
    else
      reason -> not_kept(name, from_version, to_version, reason)
    end
  rescue
    # This runs in the middle of an upgrade, which a record of it must never stop
    error ->
      not_kept(name, to_string(data.from_version), to_string(data.to_version), error)
  end

  def save(_data), do: :ok

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  # Nothing to keep when the relup touches no application's code, only DeployEx's own
  # runtime_config/version_update/protocols/pipelines/jobs instructions
  defp keep(_name, _from_version, _to_version, []), do: :ok

  defp keep(name, from_version, to_version, apps) do
    case Catalog.add_appup(name, %{
           from_version: from_version,
           to_version: to_version,
           inserted_at: NaiveDateTime.utc_now(),
           apps: apps
         }) do
      :ok -> :ok
      reason -> not_kept(name, from_version, to_version, reason)
    end
  end

  defp app_entry(current_path, app, vsn) do
    ebin = "#{current_path}/lib/#{app}-#{vsn}/ebin"
    jellyfish_file = "#{ebin}/jellyfish.json"

    with {:ok, appup} <- File.read("#{ebin}/#{app}.appup"),
         {:ok, jellyfish_raw} <- File.read(jellyfish_file) do
      jellyfish = Jellyfish.decode_jellyfish_file(jellyfish_file)

      %{
        app: app,
        vsn: vsn,
        appup: appup,
        jellyfish: %{
          name: jellyfish.name,
          type: jellyfish.type,
          from: jellyfish.from,
          to: jellyfish.to,
          raw: jellyfish_raw
        }
      }
    else
      {:error, reason} -> not_kept_app(app, vsn, reason)
    end
  rescue
    error -> not_kept_app(app, vsn, error)
  end

  defp not_kept_app(app, vsn, reason) do
    Logger.warning("Could not keep the appup of #{app} #{vsn}, reason: #{inspect(reason)}")
    nil
  end

  # A relup can hold a script for each version it upgrades from
  defp script_from(up, from_version) do
    case Enum.find(up, fn {vsn, _description, _script} -> to_string(vsn) == from_version end) do
      {_vsn, _description, script} -> {:ok, script}
      nil -> {:error, {:no_script_from, from_version}}
    end
  end

  defp not_kept(name, from_version, to_version, reason) do
    Logger.warning(
      "Could not keep the appups of #{name} #{from_version} -> #{to_version}, " <>
        "reason: #{inspect(reason)}"
    )

    :ok
  end
end
