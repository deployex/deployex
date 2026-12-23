defmodule Deployer.Resources.OsProcess do
  @moduledoc """
  CPU time and memory of an OS process and of every process it started, read from the OS.

  It is how an instance with no OTP node is sampled: there is no runtime counter to ask
  for over RPC, and the application is often more than the process DeployEx started, a web
  server with its workers or a pool of processes for the heavy work. One process alone
  would report the part that does the least.

  The CPU time is cumulative, so the share of a CPU is the difference between two samples,
  as it is for a BEAM node. The `pcpu` of `ps` is not used: on Linux it is the CPU time
  over the whole life of the process, which never shows what the process does now.
  """

  alias Host.Commander

  # The unit of the times in /proc/<pid>/stat. The kernel reports them to user space in
  # USER_HZ, which is 100 on every architecture DeployEx is built for
  @clock_ticks_per_second 100

  @type sample :: %{cpu_ms: non_neg_integer(), memory: non_neg_integer()}

  @doc """
  The CPU time, in milliseconds, and the resident memory, in bytes, of each of `pids`
  summed with its descendants. A pid that no longer runs is left out.

  The memory of a tree counts the pages its processes share once for each of them, so it
  can be above what the tree really takes.
  """
  @spec sample(pids :: [pos_integer()]) :: %{pos_integer() => sample()}
  def sample([]), do: %{}

  def sample(pids) do
    case Commander.run("ps -eo pid=,ppid=,rss=,cputime=", [:sync, :stdout]) do
      {:ok, output} -> output |> rows() |> trees(pids)
      {:error, output} when is_list(output) -> output |> rows() |> trees(pids)
      _ -> %{}
    end
  end

  @doc false
  # One row of ps for each process: its parent, its memory in kilobytes and its CPU time
  @spec rows(output :: keyword()) :: %{pos_integer() => map()}
  def rows(output) do
    output
    |> Keyword.get(:stdout, [])
    |> Enum.join()
    |> String.split("\n", trim: true)
    |> Enum.reduce(%{}, fn line, acc ->
      with [pid, ppid, rss, cputime] <- String.split(line),
           {pid, ""} <- Integer.parse(pid),
           {ppid, ""} <- Integer.parse(ppid),
           {rss_kb, ""} <- Integer.parse(rss),
           {:ok, cpu_ms} <- parse_cputime(cputime) do
        Map.put(acc, pid, %{ppid: ppid, memory: rss_kb * 1024, cpu_ms: cpu_ms})
      else
        _ -> acc
      end
    end)
  end

  @doc false
  # The time of ps: [[days-]hours:]minutes:seconds, with hundredths on macOS and whole
  # seconds on Linux
  @spec parse_cputime(String.t()) :: {:ok, non_neg_integer()} | :error
  def parse_cputime(cputime) do
    {days, clock} =
      case String.split(cputime, "-", parts: 2) do
        [days, clock] -> {days, clock}
        [clock] -> {"0", clock}
      end

    with {days, ""} <- Integer.parse(days),
         [seconds | larger] <- clock |> String.split(":") |> Enum.reverse(),
         {seconds, ""} <- Float.parse(seconds),
         {:ok, [minutes, hours]} <- minutes_and_hours(larger) do
      {:ok, round((((days * 24 + hours) * 60 + minutes) * 60 + seconds) * 1_000)}
    else
      _ -> :error
    end
  end

  defp minutes_and_hours(parts) when length(parts) in [1, 2] do
    parsed = Enum.map(parts, &Integer.parse/1)

    if Enum.all?(parsed, &match?({_number, ""}, &1)) do
      {:ok, parsed |> Enum.map(&elem(&1, 0)) |> Kernel.++([0]) |> Enum.take(2)}
    else
      :error
    end
  end

  defp minutes_and_hours(_parts), do: :error

  defp trees(rows, pids) do
    children = Enum.group_by(rows, fn {_pid, row} -> row.ppid end, fn {pid, _row} -> pid end)

    for pid <- pids, Map.has_key?(rows, pid), into: %{} do
      tree = descendants([pid], children, %{})

      {pid,
       %{
         cpu_ms: tree |> Enum.map(&cpu_ms(&1, rows)) |> Enum.sum(),
         memory: tree |> Enum.map(&rows[&1].memory) |> Enum.sum()
       }}
    end
  end

  # The pids already seen guard against one that ps lists as its own ancestor, which a pid
  # reused between the two columns of one listing can look like
  defp descendants([], _children, seen), do: Map.keys(seen)

  defp descendants([pid | rest], children, seen) do
    if Map.has_key?(seen, pid) do
      descendants(rest, children, seen)
    else
      descendants(Map.get(children, pid, []) ++ rest, children, Map.put(seen, pid, true))
    end
  end

  # /proc has the time in hundredths of a second where ps rounds it to a second, which is
  # most of what a process uses between two samples. Where there is no /proc, on macOS, ps
  # has the hundredths itself
  defp cpu_ms(pid, rows) do
    case proc_cpu_ms(pid) do
      {:ok, cpu_ms} -> cpu_ms
      :error -> rows[pid].cpu_ms
    end
  end

  @doc false
  @spec proc_cpu_ms(pid :: pos_integer(), proc_path :: String.t()) ::
          {:ok, non_neg_integer()} | :error
  def proc_cpu_ms(pid, proc_path \\ proc_path()) do
    with {:ok, stat} <- File.read("#{proc_path}/#{pid}/stat"),
         # The name of the command is between parentheses and can hold spaces and
         # parentheses of its own: what follows the last one is the rest of the fields
         [_pid_and_name, fields] <- :binary.split(stat, ") ", [:global]) |> split_at_last(),
         fields = String.split(fields),
         {utime, ""} <- fields |> Enum.at(11, "") |> Integer.parse(),
         {stime, ""} <- fields |> Enum.at(12, "") |> Integer.parse() do
      {:ok, div((utime + stime) * 1_000, @clock_ticks_per_second)}
    else
      _ -> :error
    end
  end

  defp split_at_last(parts) when length(parts) >= 2 do
    {name, [fields]} = Enum.split(parts, -1)
    [Enum.join(name, ") "), fields]
  end

  defp split_at_last(_parts), do: :error

  defp proc_path, do: Application.get_env(:deployer, :proc_path, "/proc")
end
