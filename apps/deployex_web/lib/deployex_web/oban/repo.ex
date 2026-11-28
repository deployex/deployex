defmodule DeployexWeb.Oban.Repo do
  @moduledoc """
  The connections to the databases of the monitored applications.

  One module for all of them: each application has its own pool, started under its own
  name with the options of its database, which is what Ecto calls a dynamic repo. Nothing
  of it is in the config of DeployEx.

  Oban opens one more connection by itself, to listen for notifications, and asks this
  module for the options to open it with. Those are the options the pool was started
  with, kept by name, and `init/2` hands them over.
  """
  use Ecto.Repo, otp_app: :deployex_web, adapter: Ecto.Adapters.Postgres

  @doc """
  Keeps the options the pool named `name` is started with.
  """
  @spec put_options(atom(), Keyword.t()) :: :ok
  def put_options(name, options), do: :persistent_term.put({__MODULE__, name}, options)

  @doc """
  The options the pool named `name` was last started with, `nil` when it never was.
  """
  @spec options(atom()) :: Keyword.t() | nil
  def options(name), do: :persistent_term.get({__MODULE__, name}, nil)

  @doc """
  Runs a query on the pool named `name`.
  """
  @spec query_on(atom(), String.t(), [term()], Keyword.t()) ::
          {:ok, term()} | {:error, Exception.t()}
  def query_on(name, sql, params, opts) do
    previous = get_dynamic_repo()
    put_dynamic_repo(name)

    try do
      query(sql, params, opts)
    rescue
      error -> {:error, error}
    catch
      :exit, reason -> {:error, RuntimeError.exception(inspect(reason))}
    after
      put_dynamic_repo(previous)
    end
  end

  # Called without a pool of that name for `config/0`, which is how Oban reads the options
  # of the connection it listens with: the pool it asks about is the dynamic repo then
  @impl Ecto.Repo
  def init(:runtime, config) do
    {:ok, Keyword.merge(config, options(get_dynamic_repo()) || [])}
  end

  def init(_context, config), do: {:ok, config}
end
