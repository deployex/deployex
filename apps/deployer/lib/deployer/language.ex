defmodule Deployer.Language do
  @moduledoc """
  Resolves a monitored app's `language` string (from its YAML config) to the
  `Deployer.Language.Adapter` implementation that knows how to start it, read its boot
  status, and hot-upgrade it.

  A string that isn't `"elixir"`, `"erlang"` or `"gleam"` resolves to
  `Deployer.Language.Unsupported` rather than raising, so a typo'd or not-yet-supported
  language still loads config and runs harmlessly instead of crashing DeployEx.
  """

  @spec adapter_for(language :: String.t() | nil) :: module()
  def adapter_for("elixir"), do: Deployer.Language.Elixir
  def adapter_for("erlang"), do: Deployer.Language.Erlang
  def adapter_for("gleam"), do: Deployer.Language.Gleam
  def adapter_for(_language), do: Deployer.Language.Unsupported
end
