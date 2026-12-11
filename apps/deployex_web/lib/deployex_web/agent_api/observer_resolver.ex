defmodule DeployexWeb.AgentApi.ObserverResolver do
  @moduledoc """
  Maps the scopes of an agent API token to what it may do in Observer Web's JSON API,
  mounted under `/v1/observer`.

  Every route there needs the `read` scope, checked by `DeployexWeb.AgentApi.Auth` before
  the request reaches Observer Web. That alone is read-only access: the shape of the nodes,
  never what a process holds. The other scopes add to it:

    * `operate` - what puts work on a node: starting a trace, and loading a crash dump
    * `inspect` - what shows the data a process holds: the arguments of a traced call, and
      the state, messages and stack of a dumped process. That data can hold secrets
  """

  # The callbacks of Observer.Web.Resolver, without the behaviour: its access type has no
  # keyword list in Observer Web 1.3.0, although resolve_access/1 is documented to return
  # one, and Dialyzer reports the mismatch. Observer Web calls a resolver by the functions it
  # exports, so the behaviour is not needed for it to be used

  @spec resolve_user(Plug.Conn.t()) :: %{name: String.t() | nil, scopes: [String.t()]}
  def resolve_user(conn) do
    %{name: conn.assigns[:api_token_name], scopes: conn.assigns[:api_token_scopes] || []}
  end

  @spec resolve_access(%{scopes: [String.t()]}) :: [{atom(), boolean()}]
  def resolve_access(%{scopes: scopes}) do
    [
      start_trace: "operate" in scopes,
      load_crashdump: "operate" in scopes,
      inspect_state: "inspect" in scopes
    ]
  end
end
