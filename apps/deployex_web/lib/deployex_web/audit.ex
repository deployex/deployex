defmodule DeployexWeb.Audit do
  @moduledoc """
  One log line for each mutating action a signed-in dashboard user takes, mirroring
  `DeployexWeb.AgentApi.Operate.audit/5` for the Agent API.

  `DeployexWeb.Authorization` already refuses a read-only user before any of these are
  reached, so every line here was written by an admin. Each call site logs itself, right
  where the action is taken, with whatever fields identify what it did.
  """

  require Logger

  @doc """
  Logs one audit line for a dashboard action.

  `user` is a `current_user` assign: a `Foundation.Accounts.User`, or the
  `%{email: ..., role: ...}` map an OAuth or Cloudflare Access sign-in produces.

  ## Examples

      iex> DeployexWeb.Audit.log(%Foundation.Accounts.User{username: "admin"}, "restart", app: "myapp")
      :ok
  """
  @spec log(user :: term(), action :: String.t(), fields :: Keyword.t()) :: :ok
  def log(user, action, fields \\ []) do
    extra = Enum.map_join(fields, "", fn {key, value} -> " #{key}=#{inspect(value)}" end)

    Logger.info("Dashboard: user=#{identity(user)} action=#{action}#{extra}")
  end

  defp identity(%{username: username}) when is_binary(username), do: username
  defp identity(%{email: email}) when is_binary(email), do: email
  defp identity(_user), do: "unknown"
end
