defmodule Foundation.Language do
  @moduledoc """
  Resolves a monitored app's `language` string (from its YAML config) to the
  `Foundation.Language.Adapter` implementation that knows how to start it, read its boot
  status, and hot-upgrade it.

  A string that isn't `"elixir"`, `"erlang"`, `"gleam"`, `"python"`, `"go"`, `"rust"` or
  `"nodejs"` resolves to `Foundation.Language.Unsupported` rather than raising, so a typo'd
  or not-yet-supported language still loads config and runs harmlessly instead of crashing
  DeployEx.
  """

  @spec adapter_for(language :: String.t() | nil) :: module()
  def adapter_for("elixir"), do: Foundation.Language.Elixir
  def adapter_for("erlang"), do: Foundation.Language.Erlang
  def adapter_for("gleam"), do: Foundation.Language.Gleam
  def adapter_for("python"), do: Foundation.Language.Python
  def adapter_for("go"), do: Foundation.Language.Go
  def adapter_for("rust"), do: Foundation.Language.Rust
  def adapter_for("nodejs"), do: Foundation.Language.Node
  def adapter_for(_language), do: Foundation.Language.Unsupported

  @doc """
  Whether DeployEx knows how to run applications of this language.
  """
  @spec supported?(language :: String.t() | nil) :: boolean()
  def supported?(language), do: adapter_for(language) != Foundation.Language.Unsupported
end
