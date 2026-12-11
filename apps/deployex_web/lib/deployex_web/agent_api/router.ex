defmodule DeployexWeb.AgentApi.Router do
  use DeployexWeb, :router

  import Observer.Web.Router, only: [observer_api: 2]

  pipeline :read do
    plug :accepts, ["json"]
    plug DeployexWeb.AgentApi.Auth, scope: "read"
    plug :fetch_query_params
  end

  # The token check runs first, so a token with no operate scope is always audited. Only the
  # mode call has a body. Other content types pass unparsed
  pipeline :operate do
    plug DeployexWeb.AgentApi.Auth, scope: "operate"
    plug :accepts, ["json"]

    plug Plug.Parsers,
      parsers: [:json],
      pass: ["*/*"],
      json_decoder: Phoenix.json_library(),
      length: 4_096
  end

  scope "/v1", DeployexWeb.AgentApi do
    pipe_through :read

    get "/node", NodeController, :show
    get "/node/versions", NodeController, :versions
    get "/node/relups/:from_version/:to_version", NodeController, :relup
    get "/node/appups/:from_version/:to_version", NodeController, :appup
    get "/apps", AppController, :index
    get "/apps/:name", AppController, :show
    get "/apps/:name/versions", AppController, :versions
    get "/apps/:name/relups/:from_version/:to_version", AppController, :relup
    get "/apps/:name/appups/:from_version/:to_version", AppController, :appup
    get "/apps/:name/ghosted", AppController, :ghosted
    get "/apps/:name/logs", LogController, :index
  end

  # Observer Web's JSON API, for every node this DeployEx sees. The read scope lets a token
  # in, and its other scopes decide what it may do there, see ObserverResolver. A trace and
  # the load of a crash dump are a POST, which Observer Web refuses without the operate scope
  scope "/v1" do
    pipe_through :read

    observer_api("/observer", resolver: DeployexWeb.AgentApi.ObserverResolver)
  end

  scope "/v1", DeployexWeb.AgentApi do
    pipe_through :operate

    post "/apps/:name/restart", OperateController, :restart
    delete "/apps/:name/ghosted/:version", OperateController, :remove_ghosted
    # Not DELETE /ghosted: Plug drops an empty version segment, so that path would clear all
    post "/apps/:name/ghosted/clear", OperateController, :clear_ghosted
    put "/apps/:name/mode", OperateController, :set_mode
  end
end
