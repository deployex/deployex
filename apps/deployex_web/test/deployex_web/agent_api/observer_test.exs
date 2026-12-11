defmodule DeployexWeb.AgentApi.ObserverTest do
  use DeployexWeb.AgentApiCase

  alias DeployexWeb.AgentApi.ObserverResolver

  setup do
    put_api_tokens(
      Enum.join(
        [
          token_entry("ci", "read", "read-token"),
          token_entry("ops", "read+operate", "operate-token"),
          token_entry("bot", "operate", "operate-only-token")
        ],
        ","
      )
    )

    :ok
  end

  describe "GET /v1/observer" do
    test "refuses a request with no token", %{conn: conn} do
      conn = get(conn, "/v1/observer")

      assert json_response(conn, 401) == %{"errors" => %{"detail" => "Unauthorized"}}
    end

    test "refuses a token without the read scope", %{conn: conn} do
      conn = conn |> bearer("operate-only-token") |> get("/v1/observer")

      assert json_response(conn, 403) == %{"errors" => %{"detail" => "Forbidden"}}
    end

    test "answers a read token with the nodes and the endpoints", %{conn: conn} do
      conn = conn |> bearer("read-token") |> get("/v1/observer")

      assert %{"nodes" => nodes, "endpoints" => endpoints} = json_response(conn, 200)
      assert to_string(Node.self()) in nodes
      assert "crashdump" in endpoints
    end

    test "lists the crash dumps for a read token", %{conn: conn} do
      conn = conn |> bearer("read-token") |> get("/v1/observer/crashdump")

      assert %{"dumps" => dumps} = json_response(conn, 200)
      assert is_list(dumps)
    end
  end

  describe "POST /v1/observer/trace" do
    test "is refused by Observer Web for a token that only reads", %{conn: conn} do
      conn = conn |> bearer("read-token") |> post("/v1/observer/trace?module=Enum&function=map")

      assert %{"error" => "forbidden", "reason" => reason} = json_response(conn, 403)
      assert reason =~ ":start_trace"
    end

    test "gets past the access check with the operate scope", %{conn: conn} do
      # No module: the request is refused for what it asks, after the access check let it in
      conn = conn |> bearer("operate-token") |> post("/v1/observer/trace")

      assert json_response(conn, 400) == %{"error" => "missing module"}
    end
  end

  describe "resolve_access/1" do
    test "a read token changes nothing and sees no state" do
      assert ObserverResolver.resolve_access(%{scopes: ["read"]}) == [
               start_trace: false,
               load_crashdump: false,
               inspect_state: false
             ]
    end

    test "operate starts a trace and loads a crash dump" do
      access = ObserverResolver.resolve_access(%{scopes: ["read", "operate"]})

      assert access[:start_trace]
      assert access[:load_crashdump]
      refute access[:inspect_state]
    end

    test "inspect shows what a process holds, and starts nothing by itself" do
      access = ObserverResolver.resolve_access(%{scopes: ["read", "inspect"]})

      assert access[:inspect_state]
      refute access[:start_trace]
      refute access[:load_crashdump]
    end
  end

  test "resolve_user/1 is the token of the request", %{conn: conn} do
    conn = conn |> bearer("operate-token") |> get("/v1/observer")

    assert ObserverResolver.resolve_user(conn) == %{name: "ops", scopes: ["read", "operate"]}
  end
end
