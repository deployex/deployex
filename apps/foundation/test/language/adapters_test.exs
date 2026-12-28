defmodule Foundation.Language.AdaptersTest do
  # The cookie and the mTLS setting are read from the application env
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Foundation.Common
  alias Foundation.Language

  @limit ~s(if [ "$\(ulimit -n\)" = "unlimited" ] || [ "$\(ulimit -n\)" -gt 1048576 ]; ) <>
           "then ulimit -n 1048576; fi"
  @unset_deployex "unset $(env | grep -E '^(RELEASE|DEPLOYEX)_' | awk -F'=' '{print $1}')"
  @unset_erlang "unset BINDIR ELIXIR_ERL_OPTIONS ROOTDIR"

  defp state(language, sname) do
    %{
      sname: sname,
      language: language,
      env: ["GREETING=hello world", "FLAG"],
      ports: [%{key: "PORT", base: 4000}, %{key: "ADMIN_PORT", base: 4100}]
    }
  end

  defp path_export, do: "export PATH=#{Common.remove_deployex_from_path()}"
  defp cookie_export, do: "export RELEASE_COOKIE=#{Common.shell_quote(Common.cookie())}"

  describe "start_command/3" do
    test "elixir: the cookie goes before the env of the application, which can override it" do
      sname = "myelixir-abc123"

      assert Language.Elixir.start_command(state("elixir", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   cookie_export(),
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   Common.release_node_env(sname),
                   "/opt/app/bin/app start",
                   ""
                 ],
                 "\n"
               )
    end

    test "elixir: any eval pre-command goes through the release" do
      command =
        Language.Elixir.start_command(
          state("elixir", "myelixir-abc123"),
          "/opt/app/bin/app",
          "eval MyApp.Release.migrate"
        )

      assert String.ends_with?(command, "/opt/app/bin/app eval MyApp.Release.migrate\n")
    end

    test "elixir: a pre-command that is not eval is run as written, with the same environment" do
      sname = "myelixir-abc123"
      state = state("elixir", sname)

      script = Language.Elixir.start_command(state, "/opt/app/bin/app", "./migrate.sh")
      eval = Language.Elixir.start_command(state, "/opt/app/bin/app", "eval MyApp.migrate")

      # Not prefixed with the executable of the release
      assert String.ends_with?(script, "\n./migrate.sh\n")
      refute script =~ "/opt/app/bin/app"

      # What comes before it is what an eval pre-command gets: the env of the application
      # and its ports, with DeployEx's own variables unset
      assert String.replace_suffix(script, "./migrate.sh\n", "") ==
               String.replace_suffix(eval, "/opt/app/bin/app eval MyApp.migrate\n", "")

      assert script =~ @unset_deployex
      assert script =~ "export GREETING='hello world' FLAG "
    end

    test "erlang: the release is run in the foreground, with what relx reads from the env" do
      sname = "myerlang-abc123"

      assert Language.Erlang.start_command(state("erlang", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   "export RELX_REPLACE_OS_VARS=true",
                   Common.release_node_env(sname),
                   cookie_export(),
                   ~s(export RELEASE_SSL_OPTIONS="#{ssl_options()}"),
                   "/opt/app/bin/app foreground",
                   ""
                 ],
                 "\n"
               )
    end

    test "gleam: the shipment is run with erl, named and with the cookie as arguments" do
      sname = "mygleam-abc123"

      assert Language.Gleam.start_command(state("gleam", sname), "/opt/app/shipment", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   "PACKAGE=mygleam",
                   "BASE=/opt/app/shipment",
                   # One line: the script continues each line of the erl call with a backslash
                   ~s(erl   -pa "$BASE"/*/ebin   -eval "$PACKAGE@@main:run\($PACKAGE\)"   -noshell   ) <>
                     "#{ssl_options()}   #{Common.erl_name_argument(sname)}   " <>
                     "-setcookie #{Common.shell_quote(Common.cookie())}",
                   ""
                 ],
                 "\n"
               )
    end

    test "python: the executable is run with python3, with what the environment gives it" do
      sname = "mypython-abc123"

      assert Language.Python.start_command(state("python", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   # The interpreter the release brings, with its packages, when it has one
                   ~s(if [ -x "/opt/app/venv/bin/python3" ]; then),
                   ~s(  exec "/opt/app/venv/bin/python3" -u "/opt/app/bin/app"),
                   "fi",
                   ~s(exec python3 -u "/opt/app/bin/app"),
                   ""
                 ],
                 "\n"
               )
    end

    test "python: a pre-command script gets no node name or cookie either - there is no release" do
      state = state("python", "mypython-abc123")

      script = Language.Python.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      assert String.ends_with?(script, "\n./migrate.sh\n")
      refute script =~ "/opt/app/bin/app"
      refute script =~ "RELEASE_NODE"
      refute script =~ "RELEASE_COOKIE"
    end

    test "go: the binary is execed directly, with what the environment gives it" do
      sname = "mygo-abc123"

      assert Language.Go.start_command(state("go", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   ~s(exec "/opt/app/bin/app"),
                   ""
                 ],
                 "\n"
               )
    end

    test "go: a pre-command script gets no node name or cookie either - there is no release" do
      state = state("go", "mygo-abc123")

      script = Language.Go.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      assert String.ends_with?(script, "\n./migrate.sh\n")
      refute script =~ "/opt/app/bin/app"
      refute script =~ "RELEASE_NODE"
      refute script =~ "RELEASE_COOKIE"
    end

    test "rust: the binary is execed directly, with what the environment gives it" do
      sname = "myrust-abc123"

      assert Language.Rust.start_command(state("rust", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   ~s(exec "/opt/app/bin/app"),
                   ""
                 ],
                 "\n"
               )
    end

    test "rust: a pre-command script gets no node name or cookie either - there is no release" do
      state = state("rust", "myrust-abc123")

      script = Language.Rust.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      assert String.ends_with?(script, "\n./migrate.sh\n")
      refute script =~ "/opt/app/bin/app"
      refute script =~ "RELEASE_NODE"
      refute script =~ "RELEASE_COOKIE"
    end

    test "rust: non_beam_distribution_env: true exports RELEASE_NODE/RELEASE_COOKIE like a BEAM release" do
      sname = "myrust-abc123"
      state = Map.put(state("rust", sname), :non_beam_distribution_env, true)

      assert Language.Rust.start_command(state, "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   cookie_export(),
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   Common.release_node_env(sname),
                   ~s(exec "/opt/app/bin/app"),
                   ""
                 ],
                 "\n"
               )
    end

    test "rust: non_beam_distribution_env: true also applies to a pre-command script" do
      sname = "myrust-abc123"
      state = Map.put(state("rust", sname), :non_beam_distribution_env, true)

      script = Language.Rust.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      assert script =~ cookie_export()
      assert script =~ Common.release_node_env(sname)
      assert String.ends_with?(script, "\n./migrate.sh\n")
    end

    test "nodejs: the executable is run with node, with what the environment gives it" do
      sname = "mynodejs-abc123"

      assert Language.Node.start_command(state("nodejs", sname), "/opt/app/bin/app", "start") ==
               Enum.join(
                 [
                   @limit,
                   @unset_deployex,
                   @unset_erlang,
                   "export GREETING='hello world' FLAG ",
                   "export PORT='4000' ADMIN_PORT='4100' ",
                   path_export(),
                   ~s(if [ -d "/opt/app/node_modules" ]; then),
                   ~s(  export NODE_PATH="/opt/app/node_modules"),
                   "fi",
                   ~s(exec node "/opt/app/bin/app"),
                   ""
                 ],
                 "\n"
               )
    end

    test "nodejs: a pre-command script gets no node name or cookie either - there is no release" do
      state = state("nodejs", "mynodejs-abc123")

      script = Language.Node.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      assert String.ends_with?(script, "\n./migrate.sh\n")
      refute script =~ "/opt/app/bin/app"
      refute script =~ "RELEASE_NODE"
      refute script =~ "RELEASE_COOKIE"
    end

    test "an application with no env and no ports exports none" do
      state = %{state("erlang", "myerlang-abc123") | env: [], ports: []}

      assert Language.Erlang.start_command(state, "/opt/app/bin/app", "start")
             |> String.split("\n")
             |> Enum.slice(3, 3) == ["", "", path_export()]
    end

    for {language, adapter} <- [
          {"erlang", Language.Erlang},
          {"gleam", Language.Gleam},
          {"python", Language.Python},
          {"go", Language.Go},
          {"rust", Language.Rust},
          {"nodejs", Language.Node}
        ] do
      test "#{language}: a command that is not start runs as a plain script, with the same environment" do
        state = state(unquote(language), "my#{unquote(language)}-abc123")

        script = unquote(adapter).start_command(state, "/opt/app/bin/app", "./migrate.sh")

        refute script =~ "not supported"
        assert String.ends_with?(script, "\n./migrate.sh\n")
        refute script =~ "/opt/app/bin/app"
        assert script =~ @unset_deployex
        assert script =~ "export GREETING='hello world' FLAG "
      end
    end

    for {language, adapter} <- [{"erlang", Language.Erlang}, {"gleam", Language.Gleam}] do
      test "#{language}: a pre-command script also gets the node name and cookie, like \"start\" does" do
        sname = "my#{unquote(language)}-abc123"
        state = state(unquote(language), sname)

        script = unquote(adapter).start_command(state, "/opt/app/bin/app", "./migrate.sh")

        assert script =~ Common.release_node_env(sname)
        assert script =~ cookie_export()
      end
    end

    test "unsupported: a pre-command script gets no node name or cookie - DeployEx has no release to connect to" do
      state = state("zig", "myzig-abc123")

      script = Language.Unsupported.start_command(state, "/opt/app/bin/app", "./migrate.sh")

      refute script =~ "RELEASE_NODE"
      refute script =~ "RELEASE_COOKIE"
    end

    test "unsupported: \"start\" is still not run" do
      state = state("zig", "myzig-abc123")

      assert capture_log(fn ->
               assert Language.Unsupported.start_command(state, "/opt/app/bin/app", "start") =~
                        ~r/^echo "Running not supported for language: zig, /
             end) =~ "command: start"
    end
  end

  describe "the boot status that counts as ready" do
    test "is started for every language, and starting too for gleam, which never finishes" do
      for adapter <- [Language.Elixir, Language.Erlang, Language.Gleam, Language.Unsupported] do
        assert adapter.ready_from_boot_status?({:started, :started})
        refute adapter.ready_from_boot_status?({:starting, :starting})
      end

      assert Language.Gleam.ready_from_boot_status?({:starting, :started})
      refute Language.Elixir.ready_from_boot_status?({:starting, :started})
      refute Language.Erlang.ready_from_boot_status?({:starting, :started})
    end

    test "is never ready for python, go, rust or nodejs - none is a BEAM node, whatever status is asked" do
      for adapter <- [Language.Python, Language.Go, Language.Rust, Language.Node] do
        refute adapter.ready_from_boot_status?({:started, :started})
        refute adapter.ready_from_boot_status?({:starting, :started})
        refute adapter.ready_from_boot_status?({:starting, :starting})
      end
    end
  end

  describe "executable_path/2" do
    test "is the script of the release for elixir and erlang, and the shipment for gleam" do
      assert Language.Elixir.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"

      assert Language.Erlang.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"

      assert Language.Gleam.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/erlang-shipment"

      assert Language.Python.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"

      assert Language.Go.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"

      assert Language.Rust.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"

      assert Language.Node.executable_path("/srv/app/current", "myapp") ==
               "/srv/app/current/bin/myapp"
    end

    test "is nothing for a language DeployEx cannot run" do
      assert Language.Unsupported.executable_path("/srv/app/current", "myapp") == nil
    end
  end

  describe "leftover_process_pattern/2" do
    test "is the VM of the release of the instance, for the three languages" do
      for adapter <- [Language.Elixir, Language.Erlang, Language.Gleam] do
        assert adapter.leftover_process_pattern("myapp", "myapp-abc123") ==
                 "myapp/myapp-abc123/current/erts-*.*/bin/beam.smp"
      end
    end

    test "is nothing for a language whose started process is the whole application" do
      for adapter <- [
            Language.Unsupported,
            Language.Python,
            Language.Go,
            Language.Rust,
            Language.Node
          ] do
        assert adapter.leftover_process_pattern("myapp", "myapp-abc123") == nil
      end
    end
  end

  test "the shell is IEx for elixir, the Erlang shell for erlang and gleam, none otherwise" do
    assert Language.Elixir.shell_kind() == :iex
    assert Language.Erlang.shell_kind() == :erlang_shell
    assert Language.Gleam.shell_kind() == :erlang_shell
    assert Language.Unsupported.shell_kind() == nil
    assert Language.Python.shell_kind() == nil
    assert Language.Go.shell_kind() == nil
    assert Language.Rust.shell_kind() == nil
    assert Language.Node.shell_kind() == nil
  end

  test "only an elixir node can run the readiness function of the YAML" do
    assert Language.Elixir.readiness_function_supported?()

    for adapter <- [
          Language.Erlang,
          Language.Gleam,
          Language.Unsupported,
          Language.Python,
          Language.Go,
          Language.Rust,
          Language.Node
        ] do
      refute adapter.readiness_function_supported?()
    end
  end

  test "only the three Beam languages ever join OTP distribution" do
    for adapter <- [Language.Elixir, Language.Erlang, Language.Gleam] do
      assert adapter.otp_distribution_supported?()
    end

    for adapter <- [
          Language.Unsupported,
          Language.Python,
          Language.Go,
          Language.Rust,
          Language.Node
        ] do
      refute adapter.otp_distribution_supported?()
    end
  end

  test "only rust's start_command/3 reads non_beam_distribution_env" do
    assert Language.Rust.non_beam_distribution_env_supported?()

    for adapter <- [
          Language.Unsupported,
          Language.Elixir,
          Language.Erlang,
          Language.Gleam,
          Language.Python,
          Language.Go,
          Language.Node
        ] do
      refute adapter.non_beam_distribution_env_supported?()
    end
  end

  test "only elixir and erlang hot upgrade" do
    assert Language.Elixir.hot_upgrade_supported?()
    assert Language.Erlang.hot_upgrade_supported?()
    refute Language.Gleam.hot_upgrade_supported?()
    refute Language.Python.hot_upgrade_supported?()
    refute Language.Go.hot_upgrade_supported?()
    refute Language.Rust.hot_upgrade_supported?()
    refute Language.Node.hot_upgrade_supported?()
  end

  describe "the hot upgrade hooks of erlang" do
    @describetag :tmp_dir

    setup %{tmp_dir: tmp_dir} do
      File.mkdir_p!("#{tmp_dir}/releases")
      File.mkdir_p!("#{tmp_dir}/bin")
      :ok
    end

    test "prepare_release_path/3 names the .rel file after the version", %{tmp_dir: tmp_dir} do
      File.write!("#{tmp_dir}/releases/myapp.rel", "rel")

      assert :ok = Language.Erlang.prepare_release_path("myapp", "1.2.3", tmp_dir)

      refute File.exists?("#{tmp_dir}/releases/myapp.rel")
      assert File.read!("#{tmp_dir}/releases/myapp-1.2.3.rel") == "rel"
    end

    test "prepare_release_path/3 leaves a release with no plain .rel as it is", %{
      tmp_dir: tmp_dir
    } do
      File.write!("#{tmp_dir}/releases/myapp-1.2.3.rel", "already named")

      assert capture_log(fn ->
               assert :ok = Language.Erlang.prepare_release_path("myapp", "1.2.3", tmp_dir)
             end) == ""

      assert File.read!("#{tmp_dir}/releases/myapp-1.2.3.rel") == "already named"
    end

    test "prepare_release_path/3 logs a rename that fails, and does not raise", %{
      tmp_dir: tmp_dir
    } do
      File.write!("#{tmp_dir}/releases/myapp.rel", "rel")
      # A directory where the renamed file would go
      File.mkdir_p!("#{tmp_dir}/releases/myapp-1.2.3.rel/in-the-way")

      log =
        capture_log(fn ->
          assert :ok = Language.Erlang.prepare_release_path("myapp", "1.2.3", tmp_dir)
        end)

      assert log =~ "Could not rename #{tmp_dir}/releases/myapp.rel"
      assert File.exists?("#{tmp_dir}/releases/myapp.rel")
    end

    test "finalize_permanent_binary/3 makes the script of the version the one that starts", %{
      tmp_dir: tmp_dir
    } do
      File.write!("#{tmp_dir}/bin/myapp", "old")
      File.write!("#{tmp_dir}/bin/myapp-1.2.3", "new")

      assert :ok = Language.Erlang.finalize_permanent_binary("myapp", "1.2.3", tmp_dir)

      assert File.read!("#{tmp_dir}/bin/myapp") == "new"
    end
  end

  test "the hooks of the other languages do nothing" do
    for adapter <- [
          Language.Elixir,
          Language.Gleam,
          Language.Unsupported,
          Language.Python,
          Language.Go,
          Language.Rust,
          Language.Node
        ] do
      assert :ok = adapter.prepare_release_path("myapp", "1.2.3", "/nonexistent")
      assert :ok = adapter.finalize_permanent_binary("myapp", "1.2.3", "/nonexistent")
    end
  end

  defp ssl_options do
    if Common.mtls_certificate(),
      do: "-proto_dist inet_tls -ssl_dist_optfile /tmp/inet_tls.conf",
      else: ""
  end
end
