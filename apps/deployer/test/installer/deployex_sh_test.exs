defmodule Deployer.Installer.DeployexShTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  @installer Path.expand("../../../../devops/installer/deployex.sh", __DIR__)
  @url "s3://releases-bucket/deployex/0.10.1/checksum.txt"

  # Stands in for aws and wget: records its arguments, one per line. With FAKE_FAIL set, it fails
  # with the multi-line output the AWS CLI gave for a missing profile in a live run
  @fake_cli ~S"""
  #!/bin/bash
  printf '%s\n' "$@" > "${FAKE_ARGS_DIR}/$(basename "$0")"
  if [[ -n "${FAKE_FAIL}" ]]; then
    printf '\naws: [ERROR]: The config profile (deployex) could not be found\n' >&2
    exit 1
  fi
  """

  # The installer parses its arguments when it runs, so load only the function under test.
  # aws_region is set here, since the BEAM drops an empty variable from the environment.
  @run_fetch ~S"""
  eval "$(sed -n '/^fetch_release_file() {$/,/^}$/p' "${INSTALLER}")"
  aws_region="${REGION}"
  fetch_release_file "${URL}" "${DEST}" 2>"${ERR}"
  """

  setup %{tmp_dir: tmp_dir} do
    bin = Path.join(tmp_dir, "bin")
    File.mkdir_p!(bin)

    for name <- ["aws", "wget"] do
      path = Path.join(bin, name)
      File.write!(path, @fake_cli)
      File.chmod!(path, 0o755)
    end

    %{bin: bin, dest: Path.join(tmp_dir, "checksum.txt")}
  end

  test "passes --region when aws_region is set", context do
    result = fetch_release_file(context, @url, [{"REGION", "eu-west-1"}])

    assert result.status == 0
    assert result.stderr == ""

    assert result.aws ==
             ~w(s3 cp --only-show-errors --cli-connect-timeout 30 --region eu-west-1) ++
               [@url, context.dest]
  end

  test "leaves --region out when aws_region is empty or null", context do
    for region <- ["", "null"] do
      result = fetch_release_file(context, @url, [{"REGION", region}])

      assert result.status == 0

      assert result.aws ==
               ~w(s3 cp --only-show-errors --cli-connect-timeout 30) ++ [@url, context.dest]
    end
  end

  test "a failure gives one error line with the URL and the reason, and a non-zero exit",
       context do
    result = fetch_release_file(context, @url, [{"REGION", "eu-west-1"}, {"FAKE_FAIL", "1"}])

    assert result.status != 0

    assert result.stderr ==
             "Error: cannot read #{@url}: aws: [ERROR]: The config profile (deployex) could not be found\n"
  end

  test "an https URL is read with wget, not the AWS CLI", context do
    url = "https://github.com/deployex/deployex/releases/download/0.10.1/checksum.txt"

    result = fetch_release_file(context, url, [])

    assert result.status == 0
    assert result.wget == ["--timeout=30", "--tries=3", "-O", context.dest, url]
    assert result.aws == nil
  end

  describe "release_file_name" do
    @run_name ~S"""
    eval "$(sed -n '/^release_file_name() {$/,/^}$/p' "${INSTALLER}")"
    release_file_name ubuntu-24.04 28 2>"${ERR}"
    """

    test "an x86_64 host gets the asset name without an architecture", context do
      assert release_file_name(context, "x86_64") ==
               {"deployex-ubuntu-24.04-otp-28.tar.gz\n", 0, ""}
    end

    test "an aarch64 host gets the arm64 asset", context do
      assert release_file_name(context, "aarch64") ==
               {"deployex-ubuntu-24.04-arm64-otp-28.tar.gz\n", 0, ""}
    end

    test "another architecture fails with the reason", context do
      {name, status, stderr} = release_file_name(context, "riscv64")

      assert name == ""
      assert status != 0

      assert stderr ==
               "Error: no DeployEx release for the riscv64 architecture, only x86_64 and aarch64\n"
    end
  end

  describe "verify_checksum_signature" do
    @run_verify ~S"""
    eval "$(sed -n '/^verify_checksum_signature() {$/,/^}$/p' "${INSTALLER}")"
    verify_checksum_signature "${CHECKSUM_FILE}" "${SIG_FILE}" 2>"${ERR}"
    """

    setup %{tmp_dir: tmp_dir} do
      priv = Path.join(tmp_dir, "signing-key.pem")
      pub = Path.join(tmp_dir, "signing-key.pub")
      checksum_file = Path.join(tmp_dir, "checksum.txt")
      sig_file = Path.join(tmp_dir, "checksum.txt.sig")

      {_, 0} = System.cmd("openssl", ["genpkey", "-algorithm", "Ed25519", "-out", priv])
      {_, 0} = System.cmd("openssl", ["pkey", "-in", priv, "-pubout", "-out", pub])

      File.write!(checksum_file, "deadbeef  deployex-ubuntu-24.04-otp-29.tar.gz\n")

      {_, 0} =
        System.cmd("openssl", [
          "pkeyutl",
          "-sign",
          "-rawin",
          "-inkey",
          priv,
          "-in",
          checksum_file,
          "-out",
          sig_file
        ])

      %{public_key: File.read!(pub), checksum_file: checksum_file, sig_file: sig_file}
    end

    test "a correctly signed checksum file passes with no error output", context do
      assert verify_checksum_signature(context) == {0, ""}
    end

    test "a checksum file modified after signing fails with a clear error", context do
      File.write!(
        context.checksum_file,
        "deadbeef  deployex-ubuntu-24.04-otp-29.tar.gz\ntampered-extra-line\n"
      )

      assert verify_checksum_signature(context) ==
               {1, "Error: signature verification failed for #{context.checksum_file}\n"}
    end

    test "a signature made with a different key fails with a clear error",
         %{tmp_dir: tmp_dir} = context do
      other_priv = Path.join(tmp_dir, "other-key.pem")
      other_pub = Path.join(tmp_dir, "other-key.pub")

      {_, 0} = System.cmd("openssl", ["genpkey", "-algorithm", "Ed25519", "-out", other_priv])
      {_, 0} = System.cmd("openssl", ["pkey", "-in", other_priv, "-pubout", "-out", other_pub])

      assert verify_checksum_signature(%{context | public_key: File.read!(other_pub)}) ==
               {1, "Error: signature verification failed for #{context.checksum_file}\n"}
    end

    test "openssl missing from PATH errors with a clear message", %{tmp_dir: tmp_dir} = context do
      # A PATH that still finds sed (used to extract the function) but no openssl
      # anywhere on it - unlike /usr/bin, which ships openssl on macOS too.
      no_openssl_bin = Path.join(tmp_dir, "no-openssl-bin")
      File.mkdir_p!(no_openssl_bin)
      File.ln_s!(System.find_executable("sed"), Path.join(no_openssl_bin, "sed"))

      assert verify_checksum_signature(Map.put(context, :path, no_openssl_bin)) ==
               {1, "Error: openssl is required to verify the release signature\n"}
    end

    defp verify_checksum_signature(context) do
      err = Path.join(context.tmp_dir, "stderr")

      env = [
        {"PATH", Map.get(context, :path, System.get_env("PATH"))},
        {"INSTALLER", @installer},
        {"CHECKSUM_FILE", context.checksum_file},
        {"SIG_FILE", context.sig_file},
        {"DEPLOYEX_RELEASE_PUBLIC_KEY", context.public_key},
        {"ERR", err}
      ]

      {_output, status} = System.cmd("bash", ["-c", @run_verify], env: env)
      {status, File.read!(err)}
    end
  end

  describe "self_update_installer" do
    # wget is how the installer reads an https release: this one copies the file of that
    # name from a directory, and fails when the release does not have it.
    @release_wget ~S"""
    #!/bin/bash
    # wget --timeout=30 --tries=3 -O <dest> <url>
    cp "${RELEASE_DIR}/$(basename "$5")" "$4" 2>/dev/null
    """

    @run_self_update ~S"""
    for name in fetch_release_file verify_checksum_signature self_update_installer; do
      eval "$(sed -n '/^'"${name}"'() {$/,/^}$/p' "${INSTALLER}")"
    done
    aws_region=""
    self_update_installer "https://releases.example/1.0.2" "${SCRIPT}" 2>"${ERR}"
    """

    setup %{tmp_dir: tmp_dir} do
      bin = Path.join(tmp_dir, "release-bin")
      release = Path.join(tmp_dir, "release")
      priv = Path.join(tmp_dir, "signing-key.pem")
      pub = Path.join(tmp_dir, "signing-key.pub")
      script = Path.join(tmp_dir, "deployex.sh")
      File.mkdir_p!(bin)
      File.mkdir_p!(release)

      File.write!(Path.join(bin, "wget"), @release_wget)
      File.chmod!(Path.join(bin, "wget"), 0o755)

      {_, 0} = System.cmd("openssl", ["genpkey", "-algorithm", "Ed25519", "-out", priv])
      {_, 0} = System.cmd("openssl", ["pkey", "-in", priv, "-pubout", "-out", pub])

      File.write!(script, "#!/bin/bash\n# the installer on the host\n")
      File.write!(Path.join(release, "deployex.sh"), "#!/bin/bash\n# the installer of 1.0.2\n")

      context = %{
        bin: bin,
        release: release,
        private_key: priv,
        public_key: File.read!(pub),
        script: script
      }

      sign_release(context)
      context
    end

    test "replaces the script, executable, with the installer the release key signed", context do
      assert {0, err} = self_update_installer(context)
      assert err =~ "# Installer replaced, signature and checksum verified: #{context.script}"

      assert File.read!(context.script) == "#!/bin/bash\n# the installer of 1.0.2\n"
      assert Bitwise.band(File.stat!(context.script).mode, 0o777) == 0o755
      refute File.exists?(context.script <> ".new")
    end

    test "keeps the script when the new installer was changed after it was signed", context do
      File.write!(
        Path.join(context.release, "deployex.sh"),
        "#!/bin/bash\n# not the one signed\n"
      )

      assert {1, err} = self_update_installer(context)
      assert err =~ "Error: Checksum verification failed for deployex.sh"
      assert File.read!(context.script) == "#!/bin/bash\n# the installer on the host\n"
    end

    test "keeps the script when the installer and checksum.txt were replaced together", context do
      # What a release channel that was taken over can do: a new script, and a
      # checksum.txt that lists its hash. It cannot sign that checksum.txt.
      File.write!(
        Path.join(context.release, "deployex.sh"),
        "#!/bin/bash\n# not the one signed\n"
      )

      write_checksum(context)

      assert {1, err} = self_update_installer(context)
      assert err =~ "Error: signature verification failed for"
      assert File.read!(context.script) == "#!/bin/bash\n# the installer on the host\n"
    end

    test "keeps the script when the release was signed with another key",
         %{tmp_dir: tmp_dir} = context do
      other = Path.join(tmp_dir, "other-key.pem")
      {_, 0} = System.cmd("openssl", ["genpkey", "-algorithm", "Ed25519", "-out", other])
      sign_release(%{context | private_key: other})

      assert {1, err} = self_update_installer(context)
      assert err =~ "Error: signature verification failed for"
      assert File.read!(context.script) == "#!/bin/bash\n# the installer on the host\n"
    end

    test "keeps the script when the signed checksum.txt does not list the installer", context do
      # A name that ends like the installer is not the installer
      File.write!(
        Path.join(context.release, "checksum.txt"),
        "deadbeef  deployex-ubuntu-24.04-otp-29.tar.gz\ndeadbeef  not-deployex.sh\n"
      )

      sign_checksum(context)

      assert {1, err} = self_update_installer(context)
      assert err =~ "Error: No checksum found for deployex.sh"
      assert File.read!(context.script) == "#!/bin/bash\n# the installer on the host\n"
    end

    test "keeps the script when the release has no signature", context do
      File.rm!(Path.join(context.release, "checksum.txt.sig"))

      assert {1, err} = self_update_installer(context)

      assert err =~
               "Error while trying to download checksum.txt.sig from: https://releases.example/1.0.2"

      assert File.read!(context.script) == "#!/bin/bash\n# the installer on the host\n"
    end

    defp sign_release(context) do
      write_checksum(context)
      sign_checksum(context)
    end

    defp write_checksum(context) do
      {line, 0} = System.cmd("sha256sum", ["deployex.sh"], cd: context.release)

      File.write!(
        Path.join(context.release, "checksum.txt"),
        "deadbeef  deployex-ubuntu-24.04-otp-29.tar.gz\n" <> line
      )
    end

    defp sign_checksum(context) do
      {_, 0} =
        System.cmd(
          "openssl",
          ~w(pkeyutl -sign -rawin -inkey #{context.private_key} -in checksum.txt -out checksum.txt.sig),
          cd: context.release
        )
    end

    defp self_update_installer(context) do
      err = Path.join(context.tmp_dir, "stderr")

      env = [
        {"PATH", context.bin <> ":" <> System.get_env("PATH")},
        {"INSTALLER", @installer},
        {"RELEASE_DIR", context.release},
        {"SCRIPT", context.script},
        {"DEPLOYEX_RELEASE_PUBLIC_KEY", context.public_key},
        {"ERR", err}
      ]

      {_output, status} = System.cmd("bash", ["-c", @run_self_update], env: env)
      {status, File.read!(err)}
    end
  end

  describe "the crash dump of DeployEx" do
    # The path is given to DeployEx by what starts it, and Observer Web lists the directory
    # the catalog names: the three have to agree, or the dump is written where no one looks
    test "goes where the dumps of the applications go, on a host and in a container" do
      repository = Path.expand("../../../..", __DIR__)
      entrypoint = File.read!(Path.join(repository, "devops/docker/entrypoint.sh"))
      installer = File.read!(@installer)

      dump = Foundation.Catalog.crash_dump_path("deployex")
      directory = dump |> Path.dirname() |> Path.basename()
      file = Path.basename(dump)

      assert installer =~ "Environment=ERL_CRASH_DUMP=${DEPLOYEX_VAR_LIB}/#{directory}/#{file}\n"
      assert installer =~ "mkdir ${DEPLOYEX_VAR_LIB}/#{directory}\n"

      assert entrypoint =~ "mkdir -p /var/lib/deployex/#{directory}\n"
      assert entrypoint =~ "export ERL_CRASH_DUMP=/var/lib/deployex/#{directory}/#{file}\n"
    end
  end

  describe "the release key" do
    @repository Path.expand("../../../..", __DIR__)
    @key_file Path.join(@repository, "devops/installer/release-signing-key.pub")

    # The key is written where each thing that verifies with it can read it with nothing
    # else at hand: in the installer, and in the cloud-init template of each guide. A copy
    # that is left behind by a rotation verifies nothing, and says so only on a host.
    test "is the same in the installer and in every cloud-init template" do
      key = @key_file |> File.read!() |> String.split("\n", trim: true)
      assert ["-----BEGIN PUBLIC KEY-----", body, "-----END PUBLIC KEY-----"] = key

      templates =
        Path.wildcard(
          Path.join(@repository, "guides/docs/*/terraform/modules/*/cloud-config.tpl")
        )

      assert length(templates) == 5

      for file <- [@installer | templates] do
        bodies =
          ~r/-----BEGIN PUBLIC KEY-----\s+(\S+)\s+-----END PUBLIC KEY-----/
          |> Regex.scan(File.read!(file), capture: :all_but_first)
          |> List.flatten()

        assert bodies == [body],
               "the release key in #{Path.relative_to(file, @repository)} is not the one of #{Path.relative_to(@key_file, @repository)}"
      end
    end

    test "every cloud-init template verifies the installer before it runs it" do
      for file <-
            Path.wildcard(
              Path.join(@repository, "guides/docs/*/terraform/modules/*/cloud-config.tpl")
            ) do
        template = File.read!(file)

        [before_install, _after] =
          String.split(template, "/home/root/deployex.sh --install", parts: 2)

        assert before_install =~
                 "openssl pkeyutl -verify -pubin -inkey deployex-release-key.pub -rawin -in checksum.txt -sigfile checksum.txt.sig",
               "#{Path.relative_to(file, @repository)} does not verify checksum.txt"

        assert before_install =~ "grep ' deployex.sh$' checksum.txt | sha256sum -c -",
               "#{Path.relative_to(file, @repository)} does not check the installer"
      end
    end
  end

  describe "check_onepassword_env" do
    # yq and systemctl are stand-ins: yq answers the two queries the check makes, systemctl
    # prints what `systemctl show` would for the Environment and EnvironmentFiles properties
    @run_check ~S"""
    for name in onepassword_adapters service_env_names check_onepassword_env; do
      eval "$(sed -n '/^'"${name}"'() {$/,/^}$/p' "${INSTALLER}")"
    done
    DEPLOYEX_SERVICE_NAME=deployex.service
    check_onepassword_env /etc/deployex/deployex.yaml 2>"${ERR}"
    """

    @fake_yq ~S"""
    #!/bin/bash
    case "$1" in
      .secrets_adapter) echo "\"${FAKE_SECRETS_ADAPTER:-aws}\"" ;;
      *) if [[ -n "${FAKE_APP_ADAPTER}" ]]; then echo "${FAKE_APP_ADAPTER}"; fi; echo null ;;
    esac
    """

    @fake_systemctl ~S"""
    #!/bin/bash
    case "$*" in
      *"-p EnvironmentFiles"*) if [[ -n "${FAKE_ENV_FILE}" ]]; then echo "${FAKE_ENV_FILE} (ignore_errors=no)"; fi ;;
      *"-p Environment"*) echo "LANG=C.UTF-8 ${FAKE_ENVIRONMENT} TERM=xterm-256color" ;;
    esac
    """

    test "says nothing when no 1Password adapter is used", context do
      assert check_onepassword_env(context, []) == {0, ""}
    end

    test "warns when the Connect server and its token are not given to the service", context do
      {status, stderr} =
        check_onepassword_env(context, [{"FAKE_SECRETS_ADAPTER", "1password-connect"}])

      assert status == 0
      assert stderr =~ "Warning: /etc/deployex/deployex.yaml uses the 1password-connect"
      assert stderr =~ "OP_CONNECT_HOST and OP_CONNECT_TOKEN are not both set"

      # One of the two is not enough, and neither is one without a value
      {_status, stderr} =
        check_onepassword_env(context, [
          {"FAKE_SECRETS_ADAPTER", "1password-connect"},
          {"FAKE_ENVIRONMENT", "OP_CONNECT_HOST=http://connect:8080 OP_CONNECT_TOKEN="}
        ])

      assert stderr =~ "are not both set"
    end

    test "finds the variables in a file of EnvironmentFile, and never prints a value",
         %{tmp_dir: tmp_dir} = context do
      env_file = Path.join(tmp_dir, "onepassword.env")

      File.write!(env_file, """
      # the Connect server
      OP_CONNECT_HOST=http://connect.internal:8080
      OP_CONNECT_TOKEN="the-connect-token"
      """)

      # The adapter of an application counts as much as the one of DeployEx
      assert check_onepassword_env(context, [
               {"FAKE_APP_ADAPTER", "1password-connect"},
               {"FAKE_ENV_FILE", env_file}
             ]) == {0, ""}

      File.write!(env_file, "OP_CONNECT_HOST=http://connect.internal:8080\n")

      {_status, stderr} =
        check_onepassword_env(context, [
          {"FAKE_APP_ADAPTER", "1password-connect"},
          {"FAKE_ENV_FILE", env_file}
        ])

      assert stderr =~ "are not both set"
      refute stderr =~ "connect.internal"
    end

    test "finds the variables set with Environment", context do
      assert check_onepassword_env(context, [
               {"FAKE_SECRETS_ADAPTER", "1password-connect"},
               {"FAKE_ENVIRONMENT", "OP_CONNECT_HOST=http://connect:8080 OP_CONNECT_TOKEN=token"}
             ]) == {0, ""}
    end

    test "the cli adapter needs op, and a service account or a Connect server",
         %{bin: bin} = context do
      {status, stderr} =
        check_onepassword_env(context, [{"FAKE_SECRETS_ADAPTER", "1password-cli"}])

      assert status == 0
      assert stderr =~ "OP_SERVICE_ACCOUNT_TOKEN is not set for deployex.service"
      assert stderr =~ "the 1Password CLI (op) is not installed"

      op = Path.join(bin, "op")
      File.write!(op, "#!/bin/bash\n")
      File.chmod!(op, 0o755)

      for environment <- [
            "OP_SERVICE_ACCOUNT_TOKEN=ops_token",
            "OP_CONNECT_HOST=http://connect:8080 OP_CONNECT_TOKEN=token"
          ] do
        assert check_onepassword_env(context, [
                 {"FAKE_SECRETS_ADAPTER", "1password-cli"},
                 {"FAKE_ENVIRONMENT", environment}
               ]) == {0, ""}
      end
    end
  end

  defp check_onepassword_env(%{tmp_dir: tmp_dir, bin: bin}, env) do
    err = Path.join(tmp_dir, "stderr")

    for {name, script} <- [{"yq", @fake_yq}, {"systemctl", @fake_systemctl}] do
      path = Path.join(bin, name)
      File.write!(path, script)
      File.chmod!(path, 0o755)
    end

    # Only the system directories after the stand-ins, so an op installed on the machine
    # that runs the tests is not found. nil removes a variable the parent environment has
    env =
      Map.merge(
        %{
          "PATH" => bin <> ":/usr/bin:/bin",
          "INSTALLER" => @installer,
          "ERR" => err,
          "FAKE_SECRETS_ADAPTER" => nil,
          "FAKE_APP_ADAPTER" => nil,
          "FAKE_ENVIRONMENT" => nil,
          "FAKE_ENV_FILE" => nil
        },
        Map.new(env)
      )

    {_output, status} = System.cmd("bash", ["-c", @run_check], env: Enum.to_list(env))
    {status, File.read!(err)}
  end

  defp release_file_name(%{tmp_dir: tmp_dir, bin: bin}, arch) do
    err = Path.join(tmp_dir, "stderr")
    uname = Path.join(bin, "uname")
    File.write!(uname, "#!/bin/bash\necho #{arch}\n")
    File.chmod!(uname, 0o755)

    env = [
      {"PATH", bin <> ":" <> System.get_env("PATH")},
      {"INSTALLER", @installer},
      {"ERR", err}
    ]

    {output, status} = System.cmd("bash", ["-c", @run_name], env: env)
    {output, status, File.read!(err)}
  end

  defp fetch_release_file(%{tmp_dir: tmp_dir, bin: bin, dest: dest}, url, env) do
    err = Path.join(tmp_dir, "stderr")
    Enum.each(["aws", "wget"], &File.rm(Path.join(tmp_dir, &1)))

    # nil removes a variable, so the parent environment cannot set REGION or FAKE_FAIL
    env =
      Map.merge(
        %{
          "PATH" => bin <> ":" <> System.get_env("PATH"),
          "INSTALLER" => @installer,
          "URL" => url,
          "DEST" => dest,
          "ERR" => err,
          "FAKE_ARGS_DIR" => tmp_dir,
          "REGION" => nil,
          "FAKE_FAIL" => nil
        },
        Map.new(env)
      )

    {_output, status} = System.cmd("bash", ["-c", @run_fetch], env: Enum.to_list(env))

    %{
      status: status,
      stderr: File.read!(err),
      aws: recorded_args(tmp_dir, "aws"),
      wget: recorded_args(tmp_dir, "wget")
    }
  end

  defp recorded_args(tmp_dir, name) do
    case File.read(Path.join(tmp_dir, name)) do
      {:ok, content} -> String.split(content, "\n", trim: true)
      {:error, :enoent} -> nil
    end
  end
end
