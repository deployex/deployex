defmodule DeployexWeb.Oban.Resolver do
  @moduledoc """
  What Oban Web is allowed to show and do, for the user that opened it.

  The dashboard of an application shows the Oban instance of that application and no
  other. Oban Web keeps the instance that was picked last in the browser, and without
  this the pick made for one application would be used for the next one. An admin acts
  on the jobs and the queues, a read-only user looks.
  """
  @behaviour Oban.Web.Resolver

  alias DeployexWeb.Authorization

  @impl true
  def resolve_user(conn) do
    user = conn.assigns[:current_user]

    %{
      app: conn.path_params["app"],
      role: Authorization.role(user),
      name: user && (Map.get(user, :email) || Map.get(user, :username))
    }
  end

  @impl true
  def resolve_access(%{role: :admin}), do: :all
  def resolve_access(_user), do: :read_only

  @impl true
  def resolve_instances(%{app: app}) do
    case DeployexWeb.Oban.target(app) do
      %{instance: instance} -> [instance]
      nil -> []
    end
  end

  def resolve_instances(_user), do: []
end
