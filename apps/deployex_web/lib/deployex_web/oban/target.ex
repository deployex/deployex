defmodule DeployexWeb.Oban.Target do
  @moduledoc """
  What DeployEx runs for one application with an `oban` section: the connection pool to
  its database, an Oban instance that Oban Web reads and acts through, and the guard.

  The instance only looks. It has no queue and no plugin, it never stages a job, and it
  is never the leader: the leader runs the cron, the pruner and the lifeline of the
  application, and DeployEx has none of them, so it must not be elected.
  """
  use Supervisor

  alias DeployexWeb.Oban.Engine
  alias DeployexWeb.Oban.Guard
  alias DeployexWeb.Oban.Repo

  @spec start_link(DeployexWeb.Oban.target()) :: Supervisor.on_start()
  def start_link(target), do: Supervisor.start_link(__MODULE__, target, name: name(target))

  @spec name(DeployexWeb.Oban.target()) :: atom()
  def name(%{instance: instance}), do: Module.concat(instance, Target)

  # A target that cannot stay up is given up on, and started again by the next visit
  def child_spec(target) do
    %{
      id: name(target),
      start: {__MODULE__, :start_link, [target]},
      type: :supervisor,
      restart: :temporary
    }
  end

  @doc """
  The options of the Oban instance of a target.
  """
  @spec oban_options(DeployexWeb.Oban.target()) :: Keyword.t()
  def oban_options(target) do
    [
      name: target.instance,
      repo: Repo,
      get_dynamic_repo: {DeployexWeb.Oban, :repo, [target.name]},
      prefix: target.config.prefix,
      engine: Engine,
      queues: false,
      plugins: false,
      peer: false,
      stager: false
    ]
  end

  @impl true
  def init(target) do
    children = [
      Supervisor.child_spec({Repo, [name: target.repo] ++ Repo.options(target.repo)}, id: Repo),
      {Oban, oban_options(target)},
      {Guard, target.instance}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
