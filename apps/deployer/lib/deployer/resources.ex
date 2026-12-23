defmodule Deployer.Resources do
  @moduledoc """
  CPU and memory of each running instance, for every language.

  `Deployer.Resources.Server` samples them every few seconds, with no change in the monitored app. The
  CPU is the share of all the cores used between two samples, for every language. For a Beam instance
  it comes from the runtime counter of its node over RPC, and the memory from the OS process of its
  VM. A language with no OTP node has no counter to ask for, so both come from the OS: the CPU time and
  the memory of the process DeployEx started, summed with the ones of every process it started, see
  `Deployer.Resources.OsProcess`. The process, port and atom counts come from ObserverWeb, through
  `Sentinel.Watchdog`, and stay Beam-only either way.
  """

  alias Deployer.Resources.Server

  @type t :: %__MODULE__{
          sname: String.t(),
          cpu: float() | nil,
          cores: pos_integer() | nil,
          memory: non_neg_integer() | nil,
          sampled_at: DateTime.t() | nil
        }

  defstruct [:sname, :cpu, :cores, :memory, :sampled_at]

  @doc """
  Returns the last sample of an instance, or nil when it has none.

  `cpu` is a percentage of all the host's `cores`, `memory` the resident memory in bytes.
  """
  @spec get(sname :: String.t()) :: t() | nil
  def get(sname), do: Server.get(sname)
end
