defmodule Foundation.Redacted do
  @moduledoc """
  Wraps a value so it does not print when something inspects the structure
  holding it, such as the process dictionary that the process page of the
  dashboard reads and prints whole.

  A struct is data: reading its `value` is a plain field access, which
  survives a hot upgrade of the module that created it. A closure kept for
  the same reason does not, it is tied to the exact code version that built
  it and raises once that version is purged.
  """

  @derive {Inspect, only: []}
  defstruct [:value]

  @doc "Wraps `value` so inspecting the struct hides it."
  @spec wrap(term()) :: t()
  def wrap(value), do: %__MODULE__{value: value}

  @doc "The value `wrap/1` hid."
  @spec unwrap(t()) :: term()
  def unwrap(%__MODULE__{value: value}), do: value

  @type t :: %__MODULE__{value: term()}
end
