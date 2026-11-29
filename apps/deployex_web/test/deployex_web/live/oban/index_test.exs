defmodule DeployexWeb.ObanLiveTest do
  use DeployexWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox

  alias Foundation.Yaml

  @unreachable "ecto://postgres:postgres@127.0.0.1:1/myapp"

  setup [:set_mox_global]

  setup do
    applications = Application.fetch_env!(:foundation, :applications)
    on_exit(fn -> Application.put_env(:foundation, :applications, applications) end)
    :ok
  end

  defp put_oban_applications(names) do
    applications =
      for name <- names do
        %{name: name, env: ["DATABASE_URL=#{@unreachable}"], secrets: nil, oban: %Yaml.Oban{}}
      end

    Application.put_env(:foundation, :applications, applications)
  end

  describe "signed in" do
    setup :log_in_default_user

    @tag :capture_log
    test "says how to add an application when none has an oban section", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/oban")

      assert has_element?(view, "#oban-none")
      assert html =~ "database_url_env"
      # And the sidebar does not offer the page
      refute html =~ ~s(title="Oban")
    end

    @tag :capture_log
    test "lists the applications, and the sidebar offers the page", %{conn: conn} do
      put_oban_applications(["one", "two"])

      {:ok, view, html} = live(conn, ~p"/oban")

      assert has_element?(view, "#oban-target-one")
      assert has_element?(view, "#oban-target-two")
      refute has_element?(view, "#oban-frame")
      assert html =~ ~s(title="Oban")
    end

    @tag :capture_log
    test "says why when the database of the application does not answer", %{conn: conn} do
      put_oban_applications(["one", "two"])

      {:ok, view, _html} = live(conn, ~p"/oban")
      html = view |> element("#oban-target-one") |> render_click()

      assert_patch(view, ~p"/oban?app=one")
      assert html =~ "The database does not answer"
      assert has_element?(view, "#oban-error")
      refute has_element?(view, "#oban-frame")
    end

    @tag :capture_log
    test "opens the only application without asking", %{conn: conn} do
      put_oban_applications(["only"])

      {:ok, view, _html} = live(conn, ~p"/oban")

      refute has_element?(view, "#oban-targets")
      assert has_element?(view, "#oban-error")
    end

    @tag :capture_log
    test "an application that is not configured is not selected", %{conn: conn} do
      put_oban_applications(["one", "two"])

      {:ok, view, _html} = live(conn, ~p"/oban?app=three")

      assert has_element?(view, "#oban-targets")
    end

    @tag :capture_log
    test "the dashboard of an application that is not configured goes back to the page",
         %{conn: conn} do
      assert {:error, {:redirect, %{to: "/oban"}}} = live(conn, "/oban-dash/three")
    end
  end

  describe "signed out" do
    test "the page and the dashboard ask for the login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(conn, ~p"/oban")
      assert redirected_to(get(conn, "/oban-dash/one")) == "/users/log_in"
    end
  end
end
