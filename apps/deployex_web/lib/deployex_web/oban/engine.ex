defmodule DeployexWeb.Oban.Engine do
  @moduledoc """
  The engine of Oban, with one difference: it never fetches a job.

  The Oban instance DeployEx starts for an application is there for Oban Web only, with
  no queue. Oban still starts a queue on every instance that hears a "start queue"
  signal, and a queue started in DeployEx would take the jobs of the application and
  fail each one, since their code is not here. With this engine such a queue gets
  nothing, and `DeployexWeb.Oban.Guard` stops it.
  """
  @behaviour Oban.Engine

  alias Oban.Engines.Basic

  for {function, arity} <- Basic.__info__(:functions), function not in [:fetch_jobs] do
    arguments = Macro.generate_arguments(arity, __MODULE__)

    @impl Oban.Engine
    defdelegate unquote(function)(unquote_splicing(arguments)), to: Basic
  end

  @impl Oban.Engine
  def fetch_jobs(_conf, meta, _running), do: {:ok, {meta, []}}
end
