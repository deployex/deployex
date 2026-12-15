defmodule DeployexWeb.AgentApi.AppControllerTest do
  use DeployexWeb.AgentApiCase

  import Mox

  alias Deployer.HotUpgrade.Relup
  alias DeployexWeb.Fixture.Status, as: FixtureStatus

  setup [:set_mox_global, :verify_on_exit!]

  setup %{conn: conn} do
    put_api_tokens(token_entry("ci", "read", "read-token"))
    %{conn: bearer(conn, "read-token")}
  end

  defp stub_status(monitoring \\ {:ok, FixtureStatus.list()}) do
    Deployer.StatusMock
    |> stub(:monitoring, fn -> monitoring end)
    |> stub(:ghosted_version_list, fn "test_app" ->
      [FixtureStatus.version(%{version: "4.5.7"})]
    end)
    |> stub(:history_version_list, fn "test_app", [] ->
      [
        FixtureStatus.version(%{
          version: "4.5.6",
          pre_commands: ["eval Secret.run()"],
          hot_upgrade_config_change: true
        })
      ]
    end)
  end

  describe "GET /v1/apps" do
    test "lists each monitored app, without DeployEx", %{conn: conn} do
      stub_status()

      assert %{"apps" => [app]} = conn |> get("/v1/apps") |> json_response(200)

      assert %{
               "name" => "test_app",
               "language" => "elixir",
               "replicas" => 1,
               "mode" => "automatic",
               "manual_version" => nil,
               "ghosted_versions" => ["4.5.7"],
               "readiness" => %{"type" => "otp", "checks_application_health" => false},
               "instances" => [instance]
             } = app

      assert instance == %{
               "sname" => "test_app-abc123",
               "node" =>
                 "test_app-abc123@" <>
                   (node() |> Atom.to_string() |> String.split("@") |> List.last()),
               "version" => "4.5.6",
               "status" => "running",
               "otp" => "connected",
               "last_deployment" => "full_deployment",
               "crash_restart_count" => 0,
               "force_restart_count" => 0,
               "started_at" => "2026-10-20T08:00:00Z",
               "ports" => [%{"key" => "PORT", "port" => 5678}]
             }
    end

    test "flags readiness as checking application health for http and otp+function, not plain otp or timeout",
         %{conn: conn} do
      readiness_cases = [
        {%Foundation.Yaml.Readiness{type: :otp}, false},
        {%Foundation.Yaml.Readiness{type: :otp, function: {MyApp, :ready?, 0}}, true},
        {%Foundation.Yaml.Readiness{type: :http, port_key: "PORT", path: "/ready"}, true},
        {%Foundation.Yaml.Readiness{type: :timeout}, false}
      ]

      for {readiness, expected} <- readiness_cases do
        stub_status(
          {:ok, [FixtureStatus.deployex(), FixtureStatus.application(%{readiness: readiness})]}
        )

        assert %{"readiness" => %{"type" => type, "checks_application_health" => ^expected}} =
                 conn |> get("/v1/apps/test_app") |> json_response(200)

        assert type == Atom.to_string(readiness.type)
      end
    end

    test "returns 503 when the status server does not answer", %{conn: conn} do
      stub_status({:error, :rescued})

      assert conn |> get("/v1/apps") |> json_response(503) ==
               %{"errors" => %{"detail" => "Service Unavailable"}}
    end

    test "returns 503 before the first status update, not an empty list or a 404", %{conn: conn} do
      stub_status({:ok, []})

      assert conn |> get("/v1/apps") |> json_response(503)

      assert build_conn()
             |> bearer("read-token")
             |> get("/v1/apps/test_app")
             |> json_response(503)
    end
  end

  describe "GET /v1/apps/:name" do
    test "returns one app with the manual version", %{conn: conn} do
      config = %{mode: :manual, manual_version: FixtureStatus.version(%{version: "4.5.5"})}

      stub_status({:ok, [FixtureStatus.deployex(), FixtureStatus.application(%{}, config)]})

      assert %{"name" => "test_app", "mode" => "manual", "manual_version" => "4.5.5"} =
               conn |> get("/v1/apps/test_app") |> json_response(200)
    end

    test "hides the last pinned version in automatic mode", %{conn: conn} do
      config = %{mode: :automatic, manual_version: FixtureStatus.version(%{version: "4.5.5"})}

      stub_status({:ok, [FixtureStatus.deployex(), FixtureStatus.application(%{}, config)]})

      assert %{"mode" => "automatic", "manual_version" => nil} =
               conn |> get("/v1/apps/test_app") |> json_response(200)
    end

    test "returns 404 for an app that this host does not monitor", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/unknown") |> json_response(404) ==
               %{"errors" => %{"detail" => "Not Found"}}
    end

    test "does not return DeployEx as an app", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/deployex") |> json_response(404)
    end
  end

  describe "GET /v1/apps/:name/versions" do
    test "returns the version history, without the pre_commands", %{conn: conn} do
      stub_status()

      assert %{"versions" => [version]} =
               conn |> get("/v1/apps/test_app/versions") |> json_response(200)

      assert %{
               "version" => "4.5.6",
               "hash" => "local",
               "sname" => "testapp-abc123",
               "deployment" => "full_deployment",
               "hot_upgrade_config_change" => true,
               "from_version" => nil,
               "inserted_at" => inserted_at
             } = version

      assert {:ok, _at, 0} = DateTime.from_iso8601(inserted_at)

      refute Map.has_key?(version, "pre_commands")
    end

    test "returns 404 before any catalog read for an unknown name", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/..%2F..%2Fetc/versions") |> json_response(404)
    end
  end

  describe "GET /v1/apps/:name/relups/:from_version/:to_version" do
    setup do
      relup = %{
        from_version: "4.5.5",
        to_version: "4.5.6",
        summary: %{
          applications: [{"test_app", "4.5.6"}],
          modules: 2,
          updated: ["TestApp.Worker"],
          removed: [],
          applies: [],
          runtime_config: true,
          restart_emulator: false,
          instructions: 7
        },
        steps:
          Relup.steps([
            :point_of_no_return,
            {:load, {TestApp.Worker, :brutal_purge, :brutal_purge}}
          ]),
        text: "{\"4.5.6\",[{\"4.5.5\",[],[point_of_no_return]}],[]}.\n",
        inserted_at: ~N[2026-11-23 10:00:00]
      }

      :ok = Foundation.Catalog.add_relup("test_app", relup)

      on_exit(fn ->
        File.rm_rf(
          Path.join([
            Application.fetch_env!(:foundation, :var_path),
            "storage",
            "test_app",
            "deployex",
            "relup"
          ])
        )
      end)

      :ok
    end

    test "returns the relup kept for a hot upgrade, with what it does", %{conn: conn} do
      stub_status()

      assert %{
               "from_version" => "4.5.5",
               "to_version" => "4.5.6",
               "inserted_at" => "2026-11-23T10:00:00Z",
               "summary" => %{
                 "applications" => [%{"name" => "test_app", "version" => "4.5.6"}],
                 "modules" => 2,
                 "updated" => ["TestApp.Worker"],
                 "runtime_config" => true,
                 "restart_emulator" => false,
                 "instructions" => 7
               },
               "steps" => [
                 %{
                   "instruction" => "point_of_no_return",
                   "targets" => [],
                   "first" => 1,
                   "last" => 1,
                   "meaning" => "Everything before this only prepared" <> _
                 },
                 %{
                   "instruction" => "load",
                   "targets" => ["TestApp.Worker"],
                   "options" => ["brutal_purge", "brutal_purge"],
                   "meaning" => "Makes the new version of the module the current one" <> _
                 } = load
               ],
               "relup" => "{\"4.5.6\"" <> _script
             } = conn |> get("/v1/apps/test_app/relups/4.5.5/4.5.6") |> json_response(200)

      # The key that picks the description is not part of the answer
      refute Map.has_key?(load, "key")
    end

    test "returns 404 for an upgrade that has no relup, or a version that is not one", %{
      conn: conn
    } do
      stub_status()

      assert conn |> get("/v1/apps/test_app/relups/4.5.4/4.5.5") |> json_response(404)
      assert conn |> get("/v1/apps/test_app/relups/..%2F..%2Fetc/4.5.6") |> json_response(404)
    end

    test "returns 404 before any catalog read for an unknown name", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/..%2Ftest_app/relups/4.5.5/4.5.6") |> json_response(404)
    end
  end

  describe "GET /v1/apps/:name/appups/:from_version/:to_version" do
    setup do
      appup = %{
        from_version: "4.5.5",
        to_version: "4.5.6",
        inserted_at: ~N[2026-11-23 10:00:00],
        apps: [
          %{
            app: "test_app",
            vsn: "4.5.6",
            appup: "{\"4.5.6\",[{\"4.5.5\",[]}],[]}.\n",
            jellyfish: %{
              name: "test_app",
              type: "project",
              from: "4.5.5",
              to: "4.5.6",
              raw: ~s({"name":"test_app","type":"project","from":"4.5.5","to":"4.5.6"})
            }
          }
        ]
      }

      :ok = Foundation.Catalog.add_appup("test_app", appup)

      on_exit(fn ->
        File.rm_rf(
          Path.join([
            Application.fetch_env!(:foundation, :var_path),
            "storage",
            "test_app",
            "deployex",
            "appup"
          ])
        )
      end)

      :ok
    end

    test "returns the appup and jellyfish metadata kept for a hot upgrade", %{conn: conn} do
      stub_status()

      assert %{
               "from_version" => "4.5.5",
               "to_version" => "4.5.6",
               "inserted_at" => "2026-11-23T10:00:00Z",
               "apps" => [
                 %{
                   "app" => "test_app",
                   "vsn" => "4.5.6",
                   "appup" => "{\"4.5.6\"" <> _script,
                   "jellyfish" => %{
                     "name" => "test_app",
                     "type" => "project",
                     "from" => "4.5.5",
                     "to" => "4.5.6",
                     "raw" => ~s({"name":"test_app") <> _
                   }
                 }
               ]
             } = conn |> get("/v1/apps/test_app/appups/4.5.5/4.5.6") |> json_response(200)
    end

    test "returns 404 for an upgrade that has no appup, or a version that is not one", %{
      conn: conn
    } do
      stub_status()

      assert conn |> get("/v1/apps/test_app/appups/4.5.4/4.5.5") |> json_response(404)
      assert conn |> get("/v1/apps/test_app/appups/..%2F..%2Fetc/4.5.6") |> json_response(404)
    end

    test "returns 404 before any catalog read for an unknown name", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/..%2Ftest_app/appups/4.5.5/4.5.6") |> json_response(404)
    end
  end

  describe "GET /v1/apps/:name/ghosted" do
    test "returns the ghosted versions", %{conn: conn} do
      stub_status()

      assert %{"ghosted_versions" => [%{"version" => "4.5.7"}]} =
               conn |> get("/v1/apps/test_app/ghosted") |> json_response(200)
    end

    test "returns 404 for an unknown app", %{conn: conn} do
      stub_status()

      assert conn |> get("/v1/apps/unknown/ghosted") |> json_response(404)
    end

    test "lists the newest ghosted version first, as the app snapshot does", %{conn: conn} do
      older = FixtureStatus.version(%{version: "4.5.7", inserted_at: ~N[2026-10-01 10:00:00]})
      newer = FixtureStatus.version(%{version: "4.5.8", inserted_at: ~N[2026-10-02 10:00:00]})
      no_time = FixtureStatus.version(%{version: "4.5.1", inserted_at: nil})

      stub_status()

      stub(Deployer.StatusMock, :ghosted_version_list, fn "test_app" ->
        [older, no_time, newer]
      end)

      assert %{"ghosted_versions" => ghosted} =
               conn |> get("/v1/apps/test_app/ghosted") |> json_response(200)

      assert Enum.map(ghosted, & &1["version"]) == ["4.5.8", "4.5.7", "4.5.1"]

      assert %{"ghosted_versions" => ["4.5.8", "4.5.7", "4.5.1"]} =
               build_conn()
               |> bearer("read-token")
               |> get("/v1/apps/test_app")
               |> json_response(200)
    end
  end

  test "returns 404 for an unknown route", %{conn: conn} do
    assert conn |> get("/v1/unknown") |> json_response(404)
  end
end
