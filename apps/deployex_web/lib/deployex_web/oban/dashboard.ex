defmodule DeployexWeb.Oban.Dashboard do
  @moduledoc """
  The one mount of Oban Web, for every application: `/oban-dash/:app`.

  `Oban.Web.Router.oban_dashboard/2` fixes the path and the Oban instance when the router
  compiles, and the applications are only known when the YAML is read. So the routes are
  written in the router, and this module gives each request what the macro would have
  fixed: the path with the name of the application in it, and its instance.
  """
  import Phoenix.LiveView, only: [redirect: 2]

  alias DeployexWeb.Oban.Resolver
  alias Oban.Web.Router

  @doc """
  The path the dashboard of an application is served at.
  """
  @spec path(String.t()) :: String.t()
  def path(app), do: "/oban-dash/#{app}"

  @doc """
  The path the assets of Oban Web are served under, the same for every application.
  """
  @spec assets_path() :: String.t()
  def assets_path, do: "/oban-assets"

  @doc """
  The session Oban Web mounts with, the same `oban_dashboard/2` builds.

  The second argument is `assets_path/0`. It is not used here: the layout of Oban Web
  reads it from the options of the live session, where `oban_dashboard/2` puts the path
  of the dashboard.
  """
  @spec session(Plug.Conn.t(), String.t()) :: map()
  def session(conn, _assets_path) do
    app = conn.path_params["app"]

    instance =
      case DeployexWeb.Oban.target(app) do
        %{instance: instance} -> instance
        nil -> nil
      end

    Router.__session__(
      conn,
      path(app),
      instance,
      Resolver,
      "/live",
      "websocket",
      nil,
      nil
    )
  end

  @doc """
  Sends the request back to the Oban page when the application has no dashboard, or it
  cannot be started. Oban Web would wait for an instance that never comes.
  """
  def on_mount(:default, params, _session, socket) do
    case DeployexWeb.Oban.open(params["app"]) do
      {:ok, _target} -> {:cont, socket}
      {:error, _reason} -> {:halt, redirect(socket, to: "/oban")}
    end
  end
end
