defmodule Deployer.Resources.OsProcessTest do
  use ExUnit.Case, async: false

  import Mox

  alias Deployer.Resources.OsProcess

  setup :verify_on_exit!

  defp stub_ps(lines) do
    stub(Host.CommanderMock, :run, fn "ps -eo pid=,ppid=,rss=,cputime=", [:sync, :stdout] ->
      {:ok, [stdout: [Enum.join(lines, "\n") <> "\n"]]}
    end)
  end

  describe "sample/1" do
    test "asks nothing for no pid" do
      assert OsProcess.sample([]) == %{}
    end

    test "sums a process with every process below it, and nothing else" do
      stub_ps([
        "100 1 1000 00:00:10",
        "101 100 2000 00:00:20",
        "102 101 3000 00:01:00",
        "200 1 4000 00:00:05",
        "300 1 9000 00:09:00"
      ])

      assert OsProcess.sample([100, 200]) == %{
               100 => %{cpu_ms: 90_000, memory: 6_000 * 1024},
               200 => %{cpu_ms: 5_000, memory: 4_000 * 1024}
             }
    end

    test "leaves out a pid that does not run" do
      stub_ps(["100 1 1000 00:00:10"])

      assert OsProcess.sample([100, 555]) == %{100 => %{cpu_ms: 10_000, memory: 1_000 * 1024}}
    end

    test "is not caught by a listing where a process is its own ancestor" do
      stub_ps(["100 101 1000 00:00:01", "101 100 1000 00:00:01"])

      assert OsProcess.sample([100]) == %{100 => %{cpu_ms: 2_000, memory: 2_000 * 1024}}
    end

    test "skips the lines it cannot read, and answers nothing when ps cannot be run" do
      stub_ps(["  PID  PPID   RSS     TIME", "100 1 1000 00:00:10", "garbage"])
      assert OsProcess.sample([100]) == %{100 => %{cpu_ms: 10_000, memory: 1_000 * 1024}}

      stub(Host.CommanderMock, :run, fn _command, _options -> {:error, :enoent} end)
      assert OsProcess.sample([100]) == %{}
    end

    test "reads what ps printed before it failed" do
      stub(Host.CommanderMock, :run, fn _command, _options ->
        {:error, [exit_status: 256, stdout: ["100 1 1000 00:00:10\n"]]}
      end)

      assert OsProcess.sample([100]) == %{100 => %{cpu_ms: 10_000, memory: 1_000 * 1024}}
    end
  end

  describe "the time of ps" do
    test "is read with whole seconds, as Linux prints it" do
      assert OsProcess.parse_cputime("00:00:07") == {:ok, 7_000}
      assert OsProcess.parse_cputime("01:02:03") == {:ok, 3_723_000}
      assert OsProcess.parse_cputime("2-01:00:00") == {:ok, 176_400_000}
    end

    test "is read with hundredths and no hours, as macOS prints it" do
      assert OsProcess.parse_cputime("0:00.03") == {:ok, 30}
      assert OsProcess.parse_cputime("12:34.50") == {:ok, 754_500}
    end

    test "is refused when it is something else" do
      assert OsProcess.parse_cputime("soon") == :error
      assert OsProcess.parse_cputime("7") == :error
      assert OsProcess.parse_cputime("1:2:3:4") == :error
      assert OsProcess.parse_cputime("x-00:00:01") == :error
    end
  end

  describe "the time of /proc" do
    @describetag :tmp_dir

    defp write_stat(tmp_dir, pid, content) do
      File.mkdir_p!("#{tmp_dir}/#{pid}")
      File.write!("#{tmp_dir}/#{pid}/stat", content)
    end

    # The fields after the name: state, ppid, pgrp, session, tty, tpgid, flags, minflt,
    # cminflt, majflt, cmajflt, utime, stime
    @fields "S 1 100 100 0 -1 4194560 500 0 0 0 250 50 0 0 20 0 3 0 12345 1000000 200"

    test "is the user and system time, in hundredths of a second", %{tmp_dir: tmp_dir} do
      write_stat(tmp_dir, 100, "100 (python3) #{@fields}\n")

      assert OsProcess.proc_cpu_ms(100, tmp_dir) == {:ok, 3_000}
    end

    test "is found after a name with spaces and parentheses of its own", %{tmp_dir: tmp_dir} do
      write_stat(tmp_dir, 100, "100 (my worker (2) ) #{@fields}\n")

      assert OsProcess.proc_cpu_ms(100, tmp_dir) == {:ok, 3_000}
    end

    test "is nothing for a process that is gone, or a file that is something else", %{
      tmp_dir: tmp_dir
    } do
      assert OsProcess.proc_cpu_ms(999, tmp_dir) == :error

      write_stat(tmp_dir, 100, "nothing to read here\n")
      assert OsProcess.proc_cpu_ms(100, tmp_dir) == :error

      write_stat(tmp_dir, 101, "101 (python3) S 1 2\n")
      assert OsProcess.proc_cpu_ms(101, tmp_dir) == :error
    end

    test "is preferred to the one of ps, which is rounded to a second", %{tmp_dir: tmp_dir} do
      # The tests are given a path with nothing in it, see config/test.exs: it is put back,
      # or the ones that run after this one would read the /proc of this machine
      proc_path = Application.fetch_env!(:deployer, :proc_path)
      Application.put_env(:deployer, :proc_path, tmp_dir)
      on_exit(fn -> Application.put_env(:deployer, :proc_path, proc_path) end)

      write_stat(tmp_dir, 100, "100 (python3) #{@fields}\n")
      stub_ps(["100 1 1000 00:00:02", "101 100 1000 00:00:04"])

      # 3.000 s from /proc for the first, 4 s from ps for the second, which has no file
      assert OsProcess.sample([100]) == %{100 => %{cpu_ms: 7_000, memory: 2_000 * 1024}}
    end
  end
end
