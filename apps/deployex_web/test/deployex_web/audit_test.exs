defmodule DeployexWeb.AuditTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias DeployexWeb.Audit

  doctest DeployexWeb.Audit

  test "logs the signed-in username, the action and each field, in order" do
    log =
      capture_log(fn ->
        Audit.log(%Foundation.Accounts.User{username: "admin"}, "restart",
          app: "myapp",
          sname: "myapp-abc123"
        )
      end)

    assert log =~
             ~s(Dashboard: user=admin action=restart app="myapp" sname="myapp-abc123")
  end

  test "falls back to the email when there is no username" do
    log = capture_log(fn -> Audit.log(%{email: "ana@example.com", role: :admin}, "restart") end)

    assert log =~ "Dashboard: user=ana@example.com action=restart"
  end

  test "logs unknown for a user with neither field" do
    log = capture_log(fn -> Audit.log(nil, "restart") end)

    assert log =~ "Dashboard: user=unknown action=restart"
  end
end
