defmodule DeployexWeb.Router do
  use DeployexWeb, :router

  import DeployexWeb.Authorization, only: [require_admin: 2]
  import DeployexWeb.UserAuth
  import Observer.Web.Router

  alias DeployexWeb.Oban.Dashboard, as: ObanDashboard

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {DeployexWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self' 'unsafe-inline' opshealth.net *.opshealth.net data:;"
    }

    plug :fetch_current_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :metrics do
    plug :accepts, ["text"]
  end

  # health check
  scope "/", DeployexWeb do
    pipe_through :api
    get "/health", HealthController, :health
  end

  # Scraped by Prometheus or a compatible collector, see DeployexWeb.Telemetry.prometheus_metrics/0
  scope "/", DeployexWeb do
    pipe_through :metrics
    get "/metrics", MetricsController, :show
  end

  ## Authentication routes

  scope "/", DeployexWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    live_session :redirect_if_user_is_authenticated,
      on_mount: [
        {DeployexWeb.UserAuth, :redirect_if_user_is_authenticated},
        DeployexWeb.ProcessLabel
      ] do
      live "/users/log_in", UserLoginLive, :new
    end

    post "/users/log_in", UserSessionController, :create
  end

  ## OAuth (3rd-party SSO) routes, accessible while logged out. GitHub is the only provider.
  scope "/auth", DeployexWeb do
    pipe_through :browser

    get "/github", OAuthController, :request
    get "/github/callback", OAuthController, :callback
  end

  ## Log out, available to authenticated users.
  scope "/", DeployexWeb do
    pipe_through :browser

    delete "/users/log_out", UserSessionController, :delete
  end

  scope "/", DeployexWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [
        {DeployexWeb.UserAuth, :ensure_authenticated},
        # A read-only user looks: the events that change something are refused
        {DeployexWeb.Authorization, :guard_events},
        DeployexWeb.HostInfo,
        DeployexWeb.RecentEvents,
        DeployexWeb.ProcessLabel
      ] do
      live "/", ApplicationsLive, :index
      live "/logs/live", LogsLive, :live
      live "/logs/history", LogsLive, :history
      live "/applications", ApplicationsLive, :index
      live "/fleet", FleetLive, :index
      live "/applications/:name/versions", VersionsLive, :index
      live "/applications/:name/ghosted", GhostedLive, :index
      live "/applications/:name/:sname/versions", VersionsLive, :index
      live "/oban", ObanLive, :index
    end

    get "/logs/export", LogsExportController, :export

    # Oban Web, once for every application. These are the routes of `oban_dashboard/2`, written
    # here because the macro fixes the path and the Oban instance at compile time, and both
    # depend on the application, see DeployexWeb.Oban.Dashboard. A read-only user gets it too,
    # and Oban Web lets it look only, see DeployexWeb.Oban.Resolver
    scope "/", alias: false, as: false do
      live_session :oban_dashboard,
        on_mount: [
          {DeployexWeb.UserAuth, :ensure_authenticated},
          ObanDashboard,
          Oban.Web.Authentication
        ],
        # Oban Web reads the first argument as the path its assets are served under
        session: {ObanDashboard, :session, [ObanDashboard.assets_path()]},
        root_layout: {Oban.Web.Layouts, :root} do
        # The same for every application, so they are not under the name of one
        get "/oban-assets/css-:md5", Oban.Web.Assets, :css, as: :oban_web_asset
        get "/oban-assets/js-:md5", Oban.Web.Assets, :js, as: :oban_web_asset
        get "/oban-assets/fonts/inter-:md5", Oban.Web.Assets, :font, as: :oban_web_font

        live "/oban-dash/:app", Oban.Web.DashboardLive, :home, as: :oban_dashboard
        live "/oban-dash/:app/:page", Oban.Web.DashboardLive, :index, as: :oban_dashboard
        live "/oban-dash/:app/:page/:id", Oban.Web.DashboardLive, :show, as: :oban_dashboard
      end
    end
  end

  ## For admins: a shell on the host, the processes of a node, and the code it runs
  scope "/", DeployexWeb do
    pipe_through [:browser, :require_authenticated_user, :require_admin]

    live_session :require_admin,
      on_mount: [
        {DeployexWeb.UserAuth, :ensure_authenticated},
        {DeployexWeb.Authorization, :ensure_admin},
        DeployexWeb.HostInfo,
        DeployexWeb.RecentEvents,
        DeployexWeb.ProcessLabel
      ] do
      live "/terminal", TerminalLive, :index
      live "/embedded-observer", ObserverLive, :index
      live "/hotupgrade", HotUpgradeLive, :index
      live "/hotupgrade/apply", HotUpgradeLive, :apply
    end

    observer_dashboard("/observer")
  end

  # Other scopes may use custom stacks.
  # scope "/api", DeployexWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:deployex_web, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: DeployexWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
