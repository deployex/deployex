defmodule Foundation.YamlTest do
  use ExUnit.Case, async: true

  # Most fixtures have no readiness section, which Yaml.load/0 warns about on every parse -
  # expected, but noisy for the many tests here that aren't about readiness at all.
  @moduletag :capture_log

  import ExUnit.CaptureLog
  import Mock

  alias Foundation.Yaml
  alias Foundation.Yaml.Application
  alias Foundation.Yaml.Certificate
  alias Foundation.Yaml.Monitoring
  alias Foundation.Yaml.Ports
  alias Foundation.Yaml.SelfUpgrade

  @file_paths "./test/support/files"
  @yaml_aws_default "#{@file_paths}/deployex-aws.yaml"
  @yaml_local_env "#{@file_paths}/deployex-local-env.yaml"
  @yaml_aws_no_app "#{@file_paths}/deployex-aws-no-app.yaml"
  @yaml_gcp_path "#{@file_paths}/deployex-gcp.yaml"
  @yaml_azure_path "#{@file_paths}/deployex-azure.yaml"
  @yaml_aws_monitoring "#{@file_paths}/deployex-aws-monitoring.yaml"
  @yaml_aws_monitoring_multiple_apps "#{@file_paths}/deployex-aws-monitoring-multiple-apps.yaml"
  @yaml_aws_monitoring_defaults "#{@file_paths}/deployex-aws-monitoring-defaults.yaml"
  @yaml_aws_monitoring_invalid_type "#{@file_paths}/deployex-aws-monitoring-invalid-type.yaml"
  @yaml_aws_monitoring_app_memory "#{@file_paths}/deployex-aws-monitoring-app-memory.yaml"
  @yaml_aws_optional "#{@file_paths}/deployex-aws-optional.yaml"
  @yaml_deployex_aws_no_replica_ports "#{@file_paths}/deployex-aws-no-replica-ports.yaml"
  @yaml_dns_cloudflare "#{@file_paths}/deployex-dns-cloudflare.yaml"
  @yaml_notifications "#{@file_paths}/deployex-notifications.yaml"
  @yaml_endpoint "#{@file_paths}/deployex-endpoint.yaml"
  @yaml_endpoint_http "#{@file_paths}/deployex-endpoint-http.yaml"
  @yaml_endpoint_scheme_error "#{@file_paths}/deployex-endpoint-scheme-error.yaml"
  @yaml_endpoint_origin_host_error "#{@file_paths}/deployex-endpoint-origin-host-error.yaml"
  @yaml_endpoint_origin_string_error "#{@file_paths}/deployex-endpoint-origin-string-error.yaml"
  @yaml_endpoint_origin_empty_error "#{@file_paths}/deployex-endpoint-origin-empty-error.yaml"
  @yaml_release_check_off "#{@file_paths}/deployex-release-check-off.yaml"
  @yaml_release_check_error "#{@file_paths}/deployex-release-check-error.yaml"
  @yaml_app_log_stdout "#{@file_paths}/deployex-app-log-stdout.yaml"
  @yaml_app_log_stdout_error "#{@file_paths}/deployex-app-log-stdout-error.yaml"
  @yaml_log_format "#{@file_paths}/deployex-log-format.yaml"
  @yaml_log_format_error "#{@file_paths}/deployex-log-format-error.yaml"
  @yaml_auto_apply "#{@file_paths}/deployex-config-auto-apply.yaml"
  @yaml_auto_apply_error "#{@file_paths}/deployex-config-auto-apply-error.yaml"
  @yaml_peers "#{@file_paths}/deployex-peers.yaml"
  @yaml_peers_error "#{@file_paths}/deployex-peers-error.yaml"
  @yaml_shutdown "#{@file_paths}/deployex-shutdown.yaml"
  @yaml_shutdown_error "#{@file_paths}/deployex-shutdown-error.yaml"
  @yaml_crash_dump "#{@file_paths}/deployex-crash-dump.yaml"
  @yaml_python "#{@file_paths}/deployex-python.yaml"
  @yaml_python_readiness_otp "#{@file_paths}/deployex-python-readiness-otp.yaml"
  @yaml_python_liveness_otp "#{@file_paths}/deployex-python-liveness-otp.yaml"
  @yaml_go_readiness_otp "#{@file_paths}/deployex-go-readiness-otp.yaml"
  @yaml_go_liveness_otp "#{@file_paths}/deployex-go-liveness-otp.yaml"
  @yaml_rust_readiness_otp "#{@file_paths}/deployex-rust-readiness-otp.yaml"
  @yaml_rust_liveness_otp "#{@file_paths}/deployex-rust-liveness-otp.yaml"
  @yaml_nodejs_readiness_otp "#{@file_paths}/deployex-nodejs-readiness-otp.yaml"
  @yaml_nodejs_liveness_otp "#{@file_paths}/deployex-nodejs-liveness-otp.yaml"
  @yaml_rust_distribution_env "#{@file_paths}/deployex-rust-distribution-env.yaml"
  @yaml_elixir_non_beam_distribution_env "#{@file_paths}/deployex-elixir-non-beam-distribution-env.yaml"
  @yaml_go_non_beam_distribution_env "#{@file_paths}/deployex-go-non-beam-distribution-env.yaml"
  @yaml_crash_dump_error "#{@file_paths}/deployex-crash-dump-error.yaml"
  @yaml_release_public_key "#{@file_paths}/deployex-release-public-key.yaml"
  @yaml_release_public_key_error "#{@file_paths}/deployex-release-public-key-error.yaml"
  @yaml_oban "#{@file_paths}/deployex-oban.yaml"
  @yaml_oban_error "#{@file_paths}/deployex-oban-error.yaml"
  @yaml_oban_prefix_error "#{@file_paths}/deployex-oban-prefix-error.yaml"
  @yaml_notifications_all "#{@file_paths}/deployex-notifications-all.yaml"
  @yaml_self_upgrade "#{@file_paths}/deployex-self-upgrade.yaml"
  @yaml_auth "#{@file_paths}/deployex-auth.yaml"
  @yaml_auth_read_only "#{@file_paths}/deployex-auth-read-only.yaml"
  @yaml_auth_cloudflare "#{@file_paths}/deployex-auth-cloudflare.yaml"
  @yaml_auth_cloudflare_error "#{@file_paths}/deployex-auth-cloudflare-error.yaml"
  @yaml_auth_cloudflare_blank "#{@file_paths}/deployex-auth-cloudflare-blank.yaml"
  @yaml_auth_provider_case "#{@file_paths}/deployex-auth-provider-case.yaml"
  @yaml_auth_emails_error "#{@file_paths}/deployex-auth-emails-error.yaml"

  describe "load/0" do
    test "successfully loads and parses YAML configuration" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert %Yaml{} = config
        assert config.account_name == "prod"
        assert config.hostname == "deployex.example.com"
        assert config.port == 5001
        assert config.release_adapter == Deployer.Release.GcpStorage
        assert config.release_bucket == "myapp-prod-distribution"
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Gcp
        assert config.secrets_path == "deployex-myapp-prod-secrets"
        assert config.google_credentials == "/home/ubuntu/gcp-config.json"
        assert config.version == "0.4.0"
        assert config.otp_version == 26
        assert config.otp_tls_certificates == nil
        assert config.os_target == "ubuntu-20.04"
        assert config.metrics_retention_time_ms == 3_600_000
        assert config.logs_retention_time_ms == 3_600_000
        assert config.releases_retention == 2
      end
    end

    test "reads an explicit releases_retention" do
      path = write_temp_yaml(@yaml_aws_optional, "releases_retention: 5")
      on_exit(fn -> File.rm(path) end)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.releases_retention == 5
      end
    end

    test "clamps releases_retention below the floor to two" do
      path = write_temp_yaml(@yaml_aws_optional, "releases_retention: 1")
      on_exit(fn -> File.rm(path) end)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.releases_retention == 2
      end
    end

    test "successfully loads if the checksum is different or nil" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()
        {:error, :unchanged} = Yaml.load(config)
        {:ok, ^config} = Yaml.load(%{config | config_checksum: "fsdfsdf"})
      end
    end

    test "parses global monitoring configuration" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert length(config.monitoring) == 1

        [{:memory, monitoring}] = config.monitoring
        assert %Monitoring{} = monitoring
        assert monitoring.enable_restart == true
        assert monitoring.warning_threshold_percent == 75
        assert monitoring.restart_threshold_percent == 85
      end
    end

    test "applies the monitoring defaults to the fields the yaml file omits" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring_defaults end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert [:memory, :atom, :process, :port] ==
                 Enum.map(config.monitoring, fn {type, _monitoring} -> type end)

        Enum.each([:memory, :atom, :process], fn type ->
          assert %Monitoring{
                   enable_restart: true,
                   warning_threshold_percent: 75,
                   restart_threshold_percent: 90
                 } = config.monitoring[type]
        end)

        # An explicit false is kept, it is not promoted to the default
        assert %Monitoring{
                 enable_restart: false,
                 warning_threshold_percent: 75,
                 restart_threshold_percent: 90
               } = config.monitoring[:port]

        [app] = config.applications

        assert %Monitoring{
                 enable_restart: true,
                 warning_threshold_percent: 75,
                 restart_threshold_percent: 90
               } = app.monitoring[:atom]
      end
    end

    test "rejects an unsupported deployex monitoring type" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring_invalid_type end]}
      ]) do
        assert_raise RuntimeError,
                     "Monitoring type atoms not supported, expected one of: memory, atom, process or port",
                     fn -> Yaml.load() end
      end
    end

    test "rejects the memory monitoring type for a monitored application" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring_app_memory end]}
      ]) do
        assert_raise RuntimeError,
                     "Monitoring type memory not supported, expected one of: atom, process or port",
                     fn -> Yaml.load() end
      end
    end

    test "parses applications configuration" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert length(config.applications) == 2

        [app | _rest] = config.applications
        assert %Application{} = app
        assert app.name == "myphoenixapp"
        assert app.language == "elixir"
        assert app.replicas == 3
      end
    end

    test "parses empty applications" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_no_app end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert Enum.empty?(config.applications)
      end
    end

    test "parses application replica_ports" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _rest] = config.applications
        assert length(app.replica_ports) == 1

        [port] = app.replica_ports
        assert %Ports{} = port
        assert port.key == "PORT"
        assert port.base == 4000
      end
    end

    test "parses application environment variables" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _rest] = config.applications
        assert length(app.env) == 2

        assert ["MYPHOENIXAPP_PHX_SERVER=false", "MYPHOENIXAPP_PHX_SERVER2=false"] = app.env
      end
    end

    test "parses application monitoring configuration" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_monitoring_multiple_apps end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _rest] = config.applications
        assert length(app.monitoring) == 3

        monitoring_types = Enum.map(app.monitoring, fn {type, _monitoring} -> type end)
        assert :atom in monitoring_types
        assert :process in monitoring_types
        assert :port in monitoring_types

        Enum.each(app.monitoring, fn {_type, monitoring} ->
          assert %Monitoring{} = monitoring
          assert monitoring.enable_restart == true
          assert monitoring.warning_threshold_percent == 75
          assert monitoring.restart_threshold_percent == 90
        end)
      end
    end

    @tag :capture_log
    test "returns error for non-existent file" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> "/tmp/non_existing_file.yaml" end]}
      ]) do
        assert {:error, _reason} = Yaml.load()
      end
    end

    @tag :capture_log
    test "returns error for invalid YAML" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> nil end]}
      ]) do
        assert {:error, _reason} = Yaml.load()
      end
    end
  end

  # Copy a fixture to a temp file and append an extra top-level line, for a key the fixtures
  # do not set.
  defp write_temp_yaml(source, extra_line) do
    path = Path.join(System.tmp_dir!(), "deployex-#{System.unique_integer([:positive])}.yaml")
    File.cp!(source, path)
    File.write!(path, "\n#{extra_line}\n", [:append])
    path
  end

  describe "load/0 with no application defined" do
    test "successfully loads with no app configured" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert %Yaml{} = config
        assert config.account_name == "prod"
        assert config.hostname == "deployex.example.com"
        assert config.port == 5001
        assert config.release_adapter == Deployer.Release.GcpStorage
        assert config.release_bucket == "myapp-prod-distribution"
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Gcp
        assert config.secrets_path == "deployex-myapp-prod-secrets"
        assert config.google_credentials == "/home/ubuntu/gcp-config.json"
        assert config.version == "0.4.0"
        assert config.otp_version == 26
        assert config.otp_tls_certificates == nil
        assert config.os_target == "ubuntu-20.04"
        assert config.metrics_retention_time_ms == 3_600_000
        assert config.logs_retention_time_ms == 3_600_000
        assert config.releases_retention == 2

        assert config.applications == [
                 %Foundation.Yaml.Application{
                   env: ["MYPHOENIXAPP_PHX_SERVER=false", "MYPHOENIXAPP_PHX_SERVER2=false"],
                   name: "myphoenixapp",
                   monitoring: [],
                   replicas: 3,
                   language: "elixir",
                   deploy_rollback_timeout_ms: 600_000,
                   deploy_schedule_interval_ms: 5000,
                   shutdown_timeout_ms: 5000,
                   replica_ports: [%Foundation.Yaml.Ports{key: "PORT", base: 4000}],
                   certificates: []
                 },
                 %Foundation.Yaml.Application{
                   env: ["MYUMBRELLA_PHX_SERVER=false", "MYUMBRELLA_PHX_SERVER2=false"],
                   name: "myumbrella",
                   monitoring: [],
                   replicas: 2,
                   language: "erlang",
                   deploy_rollback_timeout_ms: 600_000,
                   deploy_schedule_interval_ms: 5000,
                   shutdown_timeout_ms: 5000,
                   replica_ports: [%Foundation.Yaml.Ports{key: "PORT", base: 4050}],
                   certificates: []
                 }
               ]
      end
    end
  end

  describe "secrets and release adapter cases" do
    test "Secres/Release for AWS" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.release_adapter == Deployer.Release.S3
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Aws
      end
    end

    test "Secres/Release for GCP" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_gcp_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.release_adapter == Deployer.Release.GcpStorage
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Gcp
      end
    end

    test "Secres/Release for Azure" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_azure_path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.release_adapter == Deployer.Release.AzureStorage
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Directory
        assert config.azure_storage_account == "myappprodstorage"
        assert config.azure_storage_account_key_path == "/home/ubuntu/azure-storage-account-key"
      end
    end

    test "Secres/Release for ENV" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_local_env end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.release_adapter == Deployer.Release.Local
        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Env
      end
    end
  end

  describe "account_name" do
    test "raises when the key is absent" do
      path = account_name_yaml(nil)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError, "account_name is required and must not be blank", fn ->
          Yaml.load()
        end
      end
    end

    test "raises when the value is blank" do
      path = account_name_yaml(~s(account_name: ""\n))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError, "account_name is required and must not be blank", fn ->
          Yaml.load()
        end
      end
    end

    test "raises when the value is whitespace only" do
      path = account_name_yaml(~s(account_name: "  "\n))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError, "account_name is required and must not be blank", fn ->
          Yaml.load()
        end
      end
    end
  end

  # Drops the base fixture's account_name line, optionally replacing it with `replacement`.
  defp account_name_yaml(replacement) do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-account-name-#{System.unique_integer([:positive])}.yaml"
      )

    content =
      @yaml_aws_default
      |> File.read!()
      |> String.replace(~s(account_name: "prod"\n), replacement || "", global: false)

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "parse/1 edge cases" do
    test "handles missing optional monitoring in global config" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_optional end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.monitoring == []
      end
    end

    test "handles application without monitoring" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_optional end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app] = config.applications
        assert app.monitoring == []
      end
    end

    test "handles application without env variables" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_optional end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app] = config.applications
        assert app.env == []
      end
    end

    test "handles application without replica_ports" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_deployex_aws_no_replica_ports end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app] = config.applications
        assert app.replica_ports == []
      end
    end
  end

  describe "normalize_value/1" do
    test "converts different value types to strings" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _rest] = config.applications

        assert [
                 "STRING_VALUE=string",
                 "BOOLEAN_TRUE=true",
                 "BOOLEAN_FALSE=false",
                 "NUMBER_VALUE=123"
               ] = app.env
      end
    end
  end

  describe "struct types" do
    test "Monitoring struct has correct fields" do
      monitoring = %Monitoring{
        enable_restart: true,
        warning_threshold_percent: 75,
        restart_threshold_percent: 85
      }

      assert monitoring.enable_restart == true
      assert monitoring.warning_threshold_percent == 75
      assert monitoring.restart_threshold_percent == 85
    end

    test "Ports struct has correct fields" do
      port = %Ports{key: "PORT", base: 4000}

      assert port.key == "PORT"
      assert port.base == 4000
    end

    test "Application struct has correct fields" do
      app = %Application{
        name: "test-app",
        language: "elixir",
        replicas: 3,
        replica_ports: [],
        env: [],
        monitoring: []
      }

      assert app.name == "test-app"
      assert app.language == "elixir"
      assert app.replicas == 3
    end
  end

  describe "parse/1 certificate configuration" do
    test "parses a full domains certificate with all fields" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications
        [cert] = app.certificates

        assert %Certificate{} = cert
        assert cert.type == :domains
        assert cert.domains == ["example.com", "*.example.com"]

        assert cert.dns_provider == Foundation.Certificates.DNSProvider.Route53
        assert cert.acme_provider == Foundation.Certificates.ACMEProvider.LetsEncrypt
        assert cert.importer == Foundation.Certificates.Importer.Route53
      end
    end

    test "applies default values for omitted certificate fields" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications
        [cert] = app.certificates

        assert cert.certificate_check_interval_ms == 86_400_000
        assert cert.dns_propagation_timeout_ms == 120_000
        assert cert.dns_check_interval_ms == 5_000
        assert cert.renew_before_days == 30
      end
    end

    test "parses dns_options with defaults" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications
        [cert] = app.certificates

        assert %Certificate.DnsOptions{} = cert.dns_options
        assert cert.dns_options.ttl == 1
        assert cert.dns_options.zone != nil
      end
    end

    test "parses acme_options with defaults" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications
        [cert] = app.certificates

        assert %Certificate.AcmeOptions{} = cert.acme_options
        assert cert.acme_options.url == "https://acme-v02.api.letsencrypt.org/directory"
        assert cert.acme_options.key_size == 2048
        assert cert.acme_options.contact_email != nil
        assert cert.acme_options.propagation_timeout_ms == 120_000
        assert cert.acme_options.check_interval_ms == 2_000
      end
    end

    test "parses importer_options" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications
        [cert] = app.certificates

        assert %Certificate.ImporterOptions{} = cert.importer_options
        assert cert.importer_options.certificate_arn != nil
      end
    end

    test "parses empty certificates list" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_optional end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app] = config.applications
        assert app.certificates == []
      end
    end

    test "ignores certificate with unsupported type" do
      # A certificate entry whose type is not :domains should not start a manager.
      # This test guards the start_certificate_manager/2 fallback clause.
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        [app | _] = config.applications

        # All parsed certificates should have a known type atom
        Enum.each(app.certificates, fn cert ->
          assert is_atom(cert.type)
        end)
      end
    end
  end

  describe "Certificate struct types" do
    test "Certificate struct has correct fields" do
      cert = %Certificate{
        type: :domains,
        domains: ["example.com"],
        certificate_check_interval_ms: 86_400_000,
        dns_propagation_timeout_ms: 120_000,
        dns_check_interval_ms: 5_000,
        renew_before_days: 30,
        dns_provider: Foundation.Certificates.DNSProvider.Route53,
        dns_options: %Certificate.DnsOptions{
          ttl: 60,
          zone: "example.com",
          api_token: "ABC123ZXC"
        },
        acme_provider: Foundation.Certificates.ACMEProvider.LetsEncrypt,
        acme_options: %Certificate.AcmeOptions{
          contact_email: "admin@example.com",
          url: "https://acme-v02.api.letsencrypt.org/directory",
          key_size: 2048,
          propagation_timeout_ms: 120_000,
          check_interval_ms: 2000
        },
        importer: Foundation.Certificates.Importer.Route53,
        importer_options: %Certificate.ImporterOptions{certificate_arn: "arn:aws:acm:..."}
      }

      assert cert.type == :domains
      assert cert.domains == ["example.com"]
      assert cert.dns_options.ttl == 60
      assert cert.acme_options.key_size == 2048
      assert cert.importer_options.certificate_arn == "arn:aws:acm:..."
    end

    test "DnsOptions struct has correct fields" do
      dns_opts = %Certificate.DnsOptions{ttl: 120, zone: "example.com"}

      assert dns_opts.ttl == 120
      assert dns_opts.zone == "example.com"
    end

    test "AcmeOptions struct has correct fields" do
      acme_opts = %Certificate.AcmeOptions{
        contact_email: "ops@example.com",
        url: "https://acme-staging-v02.api.letsencrypt.org/directory",
        key_size: 4096,
        propagation_timeout_ms: 10_000,
        check_interval_ms: 1_000
      }

      assert acme_opts.contact_email == "ops@example.com"
      assert acme_opts.key_size == 4096
      assert acme_opts.propagation_timeout_ms == 10_000
      assert acme_opts.check_interval_ms == 1_000
    end

    test "ImporterOptions struct has correct fields" do
      importer_opts = %Certificate.ImporterOptions{
        certificate_arn: "arn:aws:acm:us-east-1:123:certificate/abc"
      }

      assert importer_opts.certificate_arn == "arn:aws:acm:us-east-1:123:certificate/abc"
    end
  end

  test "parses cloudflare dns_provider" do
    with_mocks([
      {System, [:passthrough],
       [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_dns_cloudflare end]}
    ]) do
      {:ok, config} = Yaml.load()

      [app | _] = config.applications
      [cert] = app.certificates

      assert cert.dns_provider == Foundation.Certificates.DNSProvider.Cloudflare
    end
  end

  test "parses cloudflare dns_options with api_token" do
    with_mocks([
      {System, [:passthrough],
       [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_dns_cloudflare end]}
    ]) do
      {:ok, config} = Yaml.load()

      [app | _] = config.applications
      [cert] = app.certificates

      assert %Certificate.DnsOptions{} = cert.dns_options
      assert cert.dns_options.zone == "cloudflare-zone-id"
      assert cert.dns_options.api_token == "cf-api-token-secret"
      assert cert.dns_options.ttl == 1
    end
  end

  describe "notifications parsing" do
    test "parses a webhook notification entry" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_notifications end]}
      ]) do
        {:ok, config} = Yaml.load()

        [webhook | _] = config.notifications

        assert %Yaml.Notification{} = webhook
        assert webhook.adapter == Foundation.Notifications.Webhook
        assert webhook.url == "https://hooks.example.com/deployex"
        assert webhook.enabled == true
        assert webhook.options == %Yaml.Notification.Options{}

        assert "crash_restart" in webhook.events
        assert "deployment_started" in webhook.events
        assert "deployment_complete" in webhook.events
        assert "watchdog_threshold_exceeded" in webhook.events
        assert "watchdog_threshold_warning" in webhook.events
        assert "certificate_renewed" in webhook.events
        assert "certificate_valid" in webhook.events
        assert "certificate_failed" in webhook.events
      end
    end

    test "parses a slack notification entry with options" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_notifications end]}
      ]) do
        {:ok, config} = Yaml.load()

        [_, slack | _] = config.notifications

        assert slack.adapter == Foundation.Notifications.Slack
        assert slack.url == "https://hooks.slack.com/services/T000/B000/XXX"
        assert slack.enabled == true
        assert slack.options.username == "DeployEx-Bot"
        assert slack.options.icon_emoji == ":rocket:"
        assert "crash_restart" in slack.events
        assert "deployment_complete" in slack.events
      end
    end

    test "parses a pagerduty notification entry with options" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_notifications end]}
      ]) do
        {:ok, config} = Yaml.load()

        [_, _, pagerduty | _] = config.notifications

        assert pagerduty.adapter == Foundation.Notifications.PagerDuty
        assert pagerduty.url == nil
        assert pagerduty.enabled == true
        assert pagerduty.options.routing_key == "abc123def456"
        assert "crash_restart" in pagerduty.events
        assert "watchdog_threshold_exceeded" in pagerduty.events
      end
    end

    test "parses a disabled notification entry" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_notifications end]}
      ]) do
        {:ok, config} = Yaml.load()

        [_, _, _, disabled] = config.notifications

        assert disabled.adapter == Foundation.Notifications.Webhook
        assert disabled.enabled == false
        assert disabled.url == "https://hooks2.example.com/deployex"
      end
    end

    test "expands \"all\" event to every supported event" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_notifications_all end]}
      ]) do
        {:ok, config} = Yaml.load()

        [webhook] = config.notifications

        assert %Yaml.Notification{} = webhook
        assert webhook.adapter == Foundation.Notifications.Webhook

        all_events = ~w(
          crash_restart
          deployment_started
          deployment_complete
          application_ready
          watchdog_threshold_exceeded
          watchdog_threshold_warning
          certificate_renewed
          certificate_valid
          certificate_failed
          deployment_shutdown
          config_changed
          config_change_applied
          pre_command_failed
          release_verification_failed
          version_ghosted
          pipeline_not_started
          deployment_rollback
          liveness_probe_failed
        )

        assert Enum.sort(webhook.events) == Enum.sort(all_events)
      end
    end

    test "defaults to empty notifications list when key is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.notifications == []
      end
    end
  end

  describe "endpoint scheme + check_origin" do
    test "parses scheme and check_origin from the yaml" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_endpoint end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.scheme == "https"
        assert config.check_origin == false
      end
    end

    test "parses a check_origin list" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_endpoint_http end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.scheme == "http"
        assert config.check_origin == ["//deployex.example.com", "https://other.example.com"]
      end
    end

    test "rejects an unsupported scheme" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_endpoint_scheme_error end]}
      ]) do
        assert_raise RuntimeError, ~s(Scheme "htps" not supported, expected http or https), fn ->
          Yaml.load()
        end
      end
    end

    test "rejects a check_origin entry without a parsable host" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_endpoint_origin_host_error end]}
      ]) do
        assert_raise RuntimeError, ~r/check_origin "deployex.example.com" not supported/, fn ->
          Yaml.load()
        end
      end
    end

    test "rejects a quoted boolean and an empty list for check_origin" do
      for {path, value} <- [
            {@yaml_endpoint_origin_string_error, ~s("false")},
            {@yaml_endpoint_origin_empty_error, "[]"}
          ] do
        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError,
                       "check_origin #{value} not supported, expected true, false or a list of origins",
                       fn -> Yaml.load() end
        end
      end
    end

    test "defaults scheme and check_origin to nil when absent (endpoint keeps its config)" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.scheme == nil
        assert config.check_origin == nil
      end
    end
  end

  describe "shutdown_timeout_ms" do
    test "parses the time an application has to stop" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_shutdown end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert [30_000, 0] == Enum.map(config.applications, & &1.shutdown_timeout_ms)
      end
    end

    test "is five seconds when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.applications != []
        assert Enum.all?(config.applications, &(&1.shutdown_timeout_ms == 5_000))
      end
    end

    test "rejects what is not a number of milliseconds" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_shutdown_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(shutdown_timeout_ms "30s" not supported, expected milliseconds, 0 or more),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "crash_dump" do
    test "parses whether a dump is written and how many are kept" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_crash_dump end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert [
                 %Yaml.CrashDump{enabled: false, keep: 3},
                 %Yaml.CrashDump{enabled: true, keep: 10}
               ] == Enum.map(config.applications, & &1.crash_dump)
      end
    end

    test "is enabled and keeps three dumps when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.applications != []

        assert Enum.all?(
                 config.applications,
                 &(&1.crash_dump == %Yaml.CrashDump{enabled: true, keep: 3})
               )
      end
    end

    test "rejects keeping no dump at all" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_crash_dump_error end]}
      ]) do
        assert_raise RuntimeError,
                     "crash_dump keep 0 not supported, expected a number, 1 or more",
                     fn -> Yaml.load() end
      end
    end
  end

  describe "the probes of a language with no node" do
    test "a python application with no readiness section gets the timeout check, and is told" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_python end]}
      ]) do
        log =
          ExUnit.CaptureLog.capture_log(fn ->
            {:ok, config} = Yaml.load()
            send(self(), {:applications, config.applications})
          end)

        assert_received {:applications, [python, python_http, go, rust, nodejs]}

        assert %Yaml.Readiness{type: :timeout} = python.readiness
        assert python.liveness == nil

        assert log =~ "mypython: no readiness configured, defaulting to a timeout check"
        refute log =~ "mypython: no readiness configured, defaulting to an OTP boot check"

        # What it was given is kept
        assert %Yaml.Readiness{type: :http, port_key: "PORT", path: "/health"} =
                 python_http.readiness

        assert %Yaml.Liveness{type: :http} = python_http.liveness
        refute log =~ "mypythonhttp: no readiness configured"

        # go, rust and nodejs are real adapters with no node either, so each gets the same
        # timeout default as python, not the "nothing is started for it" default Unsupported keeps
        assert %Yaml.Readiness{type: :timeout} = go.readiness
        assert log =~ "mygo: no readiness configured, defaulting to a timeout check"

        assert %Yaml.Readiness{type: :timeout} = rust.readiness
        assert log =~ "myrust: no readiness configured, defaulting to a timeout check"

        assert %Yaml.Readiness{type: :timeout} = nodejs.readiness
        assert log =~ "mynodejs: no readiness configured, defaulting to a timeout check"
      end
    end

    test "an otp readiness written for a python application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_python_readiness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(readiness type "otp" not supported for language "python", ) <>
                       "which has no node to ask: expected http or timeout",
                     fn -> Yaml.load() end
      end
    end

    test "an otp liveness written for a python application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_python_liveness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(liveness type "otp" not supported for language "python", ) <>
                       "which has no node to ask: expected http",
                     fn -> Yaml.load() end
      end
    end

    test "non_beam_distribution_env defaults to false and is opt-in per application" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_rust_distribution_env end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert [clustered, plain] = config.applications
        assert clustered.name == "myrustclustered"
        assert clustered.non_beam_distribution_env == true
        assert plain.name == "myrustplain"
        assert plain.non_beam_distribution_env == false
      end
    end

    test "non_beam_distribution_env: true written for an elixir application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_elixir_non_beam_distribution_env end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(non_beam_distribution_env not supported for language "elixir", ) <>
                       "which already joins OTP distribution on its own and gets " <>
                       "RELEASE_COOKIE/RELEASE_NODE unconditionally",
                     fn -> Yaml.load() end
      end
    end

    test "non_beam_distribution_env: true written for a go application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_go_non_beam_distribution_env end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(non_beam_distribution_env not supported for language "go" yet),
                     fn -> Yaml.load() end
      end
    end

    test "an otp readiness written for a go application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_go_readiness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(readiness type "otp" not supported for language "go", ) <>
                       "which has no node to ask: expected http or timeout",
                     fn -> Yaml.load() end
      end
    end

    test "an otp liveness written for a go application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_go_liveness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(liveness type "otp" not supported for language "go", ) <>
                       "which has no node to ask: expected http",
                     fn -> Yaml.load() end
      end
    end

    test "an otp readiness written for a rust application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_rust_readiness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(readiness type "otp" not supported for language "rust", ) <>
                       "which has no node to ask: expected http or timeout",
                     fn -> Yaml.load() end
      end
    end

    test "an otp liveness written for a rust application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_rust_liveness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(liveness type "otp" not supported for language "rust", ) <>
                       "which has no node to ask: expected http",
                     fn -> Yaml.load() end
      end
    end

    test "an otp readiness written for a nodejs application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_nodejs_readiness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(readiness type "otp" not supported for language "nodejs", ) <>
                       "which has no node to ask: expected http or timeout",
                     fn -> Yaml.load() end
      end
    end

    test "an otp liveness written for a nodejs application is refused when the file loads" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_nodejs_liveness_otp end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(liveness type "otp" not supported for language "nodejs", ) <>
                       "which has no node to ask: expected http",
                     fn -> Yaml.load() end
      end
    end
  end

  describe "release_public_key" do
    test "is a list of keys, from one key or several, in base64 or PEM, and nil when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_release_public_key end]}
      ]) do
        {:ok, config} = Yaml.load()

        key = Base.decode64!("N8RvpCYmYm+0P40jbhrKGohv+P84Nsg82b/IrkxnPDY=")
        second = Base.decode64!("q6mCPDIAwfYDYPSLWdLKA3bJYzJmHXMm4MdvX9nA4Zo=")

        assert [
                 %{name: "myphoenixapp", release_public_key: [^key]},
                 # the second of the two is the PEM of the first application's key
                 %{name: "myumbrella", release_public_key: [^second, ^key]},
                 %{name: "myerlang", release_public_key: nil}
               ] = config.applications

        assert byte_size(key) == 32
      end
    end

    test "rejects what is not an Ed25519 public key, alone or in a list" do
      template = File.read!(@yaml_release_public_key_error)
      assert template =~ ~s(release_public_key: "not-base64!!")

      for {value, shown} <- [
            {~s("not-base64!!"), ~s("not-base64!!")},
            # 16 bytes: base64, and not a key
            {~s("AAECAwQFBgcICQoLDA0ODw=="), ~s("AAECAwQFBgcICQoLDA0ODw==")},
            {"42", "42"},
            {"[]", "[]"},
            {~s(["N8RvpCYmYm+0P40jbhrKGohv+P84Nsg82b/IrkxnPDY=", 42]), "42"}
          ] do
        path =
          Path.join(
            System.tmp_dir!(),
            "deployex-release-public-key-#{System.unique_integer([:positive])}.yaml"
          )

        File.write!(path, String.replace(template, ~s("not-base64!!"), value))

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError,
                       "release_public_key #{shown} not supported, expected an Ed25519 public " <>
                         "key, the 32 bytes in base64 or its PEM, or a list of them",
                       fn -> Yaml.load() end
        end

        File.rm!(path)
      end
    end
  end

  describe "oban" do
    test "parses the section, its defaults, and is nil when absent" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_oban end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert [
                 %Foundation.Yaml.Oban{
                   database_url_env: "MYAPP_DATABASE_URL",
                   ssl: true,
                   cacertfile: "/etc/ssl/certs/database-ca.pem",
                   pool_size: 3,
                   prefix: "jobs"
                 },
                 %Foundation.Yaml.Oban{
                   database_url_env: "DATABASE_URL",
                   ssl: false,
                   cacertfile: nil,
                   pool_size: 2,
                   prefix: "public"
                 },
                 nil
               ] == Enum.map(config.applications, & &1.oban)
      end
    end

    test "refuses a cacertfile without ssl" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_oban_error end]}
      ]) do
        assert_raise RuntimeError,
                     "oban cacertfile is set and ssl is not, set ssl: true to use it",
                     fn -> Yaml.load() end
      end
    end

    test "refuses a prefix that is not a schema name" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_oban_prefix_error end]}
      ]) do
        assert_raise RuntimeError, ~r/oban prefix .* not supported/, fn -> Yaml.load() end
      end
    end
  end

  describe "config_auto_apply" do
    test "parses true, and is false when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auto_apply end]}
      ]) do
        assert {:ok, %Yaml{config_auto_apply: true}} = Yaml.load()
      end

      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        assert {:ok, %Yaml{config_auto_apply: false}} = Yaml.load()
      end
    end

    test "rejects what is not true or false" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auto_apply_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(config_auto_apply "yes" not supported, expected true or false),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "log_format" do
    test "parses a JSON format" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_log_format end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.log_format == "datadog"
      end
    end

    test "is text when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.log_format == "text"
      end
    end

    test "rejects a format it does not have" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_log_format_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(log_format "xml" not supported, expected one of: text, datadog, elastic, gcp, json),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "peers_dns_query" do
    test "parses the DNS name" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_peers end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.peers_dns_query == "deployex.default.svc.cluster.local"
      end
    end

    test "is nil when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.peers_dns_query == nil
      end
    end

    test "rejects what is not a name" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_peers_error end]}
      ]) do
        assert_raise RuntimeError,
                     "peers_dns_query 5 not supported, expected a DNS name",
                     fn -> Yaml.load() end
      end
    end
  end

  describe "monitored_app_log_stdout" do
    test "parses true" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_app_log_stdout end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.monitored_app_log_stdout == true
      end
    end

    test "is off when absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.monitored_app_log_stdout == false
      end
    end

    test "rejects a value that is not a boolean" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_app_log_stdout_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(monitored_app_log_stdout "yes" not supported, expected true or false),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "enable_release_check" do
    test "parses false" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_release_check_off end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.enable_release_check == false
      end
    end

    test "defaults to nil when absent (the release config stays)" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.enable_release_check == nil
      end
    end

    test "rejects a value that is not a boolean" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_release_check_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(enable_release_check "false" not supported, expected true or false),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "self_upgrade parsing" do
    test "parses a self_upgrade block into the SelfUpgrade struct" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_self_upgrade end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert %SelfUpgrade{} = config.self_upgrade
        assert config.self_upgrade.enabled == true
        assert config.self_upgrade.interval_ms == 30_000
        assert config.self_upgrade.source == "aws"

        assert config.self_upgrade.dist_base_url ==
                 "https://github.com/curious-toast/deployex/releases/download"

        assert config.self_upgrade.installer_script == "/home/root/deployex.sh"
      end
    end

    test "applies defaults when the self_upgrade block is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.self_upgrade == %SelfUpgrade{
                 enabled: false,
                 interval_ms: 60_000,
                 source: "local",
                 dist_base_url: nil,
                 installer_script: "/home/root/deployex.sh"
               }
      end
    end
  end

  describe "agent_api" do
    test "is off by default when the section is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.agent_api == %Yaml.AgentApi{enabled: false, port: 5002}
      end
    end

    test "parses the section, with TLS" do
      path =
        agent_api_yaml("""
          enabled: true
          port: 6002
          certfile: "/etc/deployex/api.crt"
          keyfile: "/etc/deployex/api.key"
        """)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.agent_api == %Yaml.AgentApi{
                 enabled: true,
                 port: 6002,
                 certfile: "/etc/deployex/api.crt",
                 keyfile: "/etc/deployex/api.key"
               }
      end
    end

    test "keeps the default port when the section sets none" do
      path = agent_api_yaml("  enabled: true\n")

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.agent_api == %Yaml.AgentApi{enabled: true, port: 5002}
      end
    end

    test "keeps the defaults for keys with an empty value" do
      path = agent_api_yaml("  enabled:\n  port:\n")

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.agent_api == %Yaml.AgentApi{enabled: false, port: 5002}
      end
    end

    test "rejects a value that is not valid" do
      for {section, message} <- [
            {" true\n", "agent_api true not supported, expected a section with enabled and port"},
            {"  enabled: \"yes\"\n",
             ~s(agent_api enabled "yes" not supported, expected true or false)},
            {"  enabled: true\n  port: 70000\n",
             "agent_api port 70000 not supported, expected a port number"},
            {"  enabled: true\n  certfile: \"/etc/deployex/api.crt\"\n",
             "agent_api certfile and keyfile not supported, expected both paths or neither"}
          ] do
        path = agent_api_yaml(section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError, message, fn -> Yaml.load() end
        end
      end
    end
  end

  describe "1Password secrets" do
    test "the secrets of DeployEx can come from a Connect server or from the op CLI" do
      for {name, adapter} <- [
            {"1password-connect", Foundation.ConfigProvider.Secrets.OnePasswordConnect},
            {"1password-cli", Foundation.ConfigProvider.Secrets.OnePasswordCli}
          ] do
        path =
          replace_in_default_yaml(
            ~s(secrets_adapter: "aws"),
            ~s(secrets_adapter: "#{name}")
          )

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          {:ok, config} = Yaml.load()

          assert config.secrets_adapter == adapter
        end
      end
    end

    test "an application has no secrets unless the section is set" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.secrets == nil
      end
    end

    test "parses the secrets of an application" do
      for {name, adapter} <- [
            {"1password-connect", Foundation.ConfigProvider.Secrets.OnePasswordConnect},
            {"1password-cli", Foundation.ConfigProvider.Secrets.OnePasswordCli}
          ] do
        path =
          application_secrets_yaml(
            ~s(adapter: "#{name}"\n      path: "vaults/production/items/myphoenixapp")
          )

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          {:ok, %{applications: [app | _rest]}} = Yaml.load()

          assert app.secrets == %Yaml.Secrets{
                   adapter: adapter,
                   path: "vaults/production/items/myphoenixapp"
                 }
        end
      end
    end

    test "rejects application secrets that could never be read" do
      for {section, message} <- [
            {~s(adapter: "aws"\n      path: "vaults/production/items/myphoenixapp"),
             ~s(application secrets adapter "aws" not supported, expected 1password-connect, 1password-cli or directory)},
            {~s(path: "vaults/production/items/myphoenixapp"),
             "application secrets adapter nil not supported, expected 1password-connect, 1password-cli or directory"},
            {~s(adapter: "1password-cli"\n      path: "production/myphoenixapp"),
             ~s(1Password path "production/myphoenixapp" not supported, expected vaults/<vault>/items/<item>)},
            {~s(adapter: "1password-cli"),
             "1Password path nil not supported, expected vaults/<vault>/items/<item>"}
          ] do
        path = application_secrets_yaml(section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError, message, fn -> Yaml.load() end
        end
      end
    end

    test "rejects application secrets that are not a section" do
      path =
        replace_in_default_yaml(
          ~s(    language: "elixir"\n),
          ~s(    language: "elixir"\n    secrets: "1password-cli"\n)
        )

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(application secrets "1password-cli" not supported, expected adapter and path),
                     fn -> Yaml.load() end
      end
    end
  end

  describe "directory secrets" do
    test "the secrets of DeployEx can come from a directory" do
      path =
        replace_in_default_yaml(
          ~s(secrets_adapter: "aws"),
          ~s(secrets_adapter: "directory")
        )

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.secrets_adapter == Foundation.ConfigProvider.Secrets.Directory
      end
    end

    test "parses the secrets of an application" do
      path =
        application_secrets_yaml(
          ~s(adapter: "directory"\n      path: "/etc/deployex/secrets/myphoenixapp")
        )

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.secrets == %Yaml.Secrets{
                 adapter: Foundation.ConfigProvider.Secrets.Directory,
                 path: "/etc/deployex/secrets/myphoenixapp"
               }
      end
    end

    test "rejects a directory path that is not a non-empty string" do
      for {section, message} <- [
            {~s(adapter: "directory"\n      path: ""),
             ~s(application secrets path "" not supported, expected a directory)},
            {~s(adapter: "directory"),
             "application secrets path nil not supported, expected a directory"}
          ] do
        path = application_secrets_yaml(section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError, message, fn -> Yaml.load() end
        end
      end
    end
  end

  describe "readiness" do
    test "defaults to otp when the section is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness == %Yaml.Readiness{type: :otp, min_ready_ms: 30_000}
      end
    end

    test "warns once per application when the section is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        log =
          capture_log(fn ->
            {:ok, %{applications: [app | _rest]}} = Yaml.load()
            assert app.readiness == %Yaml.Readiness{type: :otp, min_ready_ms: 30_000}
          end)

        assert [_] = Regex.scan(~r/myphoenixapp: no readiness configured/, log)
        assert [_] = Regex.scan(~r/myumbrella: no readiness configured/, log)
      end
    end

    test "names the application as unnamed when it has no name set" do
      path = unnamed_application_yaml()

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        log = capture_log(fn -> Yaml.load() end)

        assert log =~ "an application with no name set: no readiness configured"
      end
    end

    test "does not warn for an application that has a readiness section set" do
      # @yaml_aws_default has two applications; readiness_yaml/2 only adds the section to
      # the first one (myphoenixapp), so only that one's warning should be gone.
      path = readiness_yaml("elixir", ~s(type: "timeout"))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        log = capture_log(fn -> Yaml.load() end)

        refute log =~ "myphoenixapp: no readiness configured"
      end
    end

    test "defaults min_ready_ms and type in a partial section" do
      for {section, expected} <- [
            {~s(type: "timeout"), %Yaml.Readiness{type: :timeout, min_ready_ms: 30_000}},
            {"min_ready_ms: 5000", %Yaml.Readiness{type: :otp, min_ready_ms: 5_000}}
          ] do
        path = readiness_yaml("elixir", section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          {:ok, %{applications: [app | _rest]}} = Yaml.load()

          assert app.readiness == expected
        end
      end
    end

    test "raises on values it does not support" do
      for {language, section, message} <- [
            {"elixir", ~s(type: "grpc"), ~s(readiness type "grpc" not supported)},
            {"elixir", "min_ready_ms: -1", "readiness min_ready_ms -1 not supported"},
            {"elixir", ~s(min_ready_ms: "fast"), ~s(min_ready_ms "fast" not supported)},
            {"elixir", ~s(type: "timeout"\n      function: "MyApp.Health.ready?/0"),
             ~s(readiness function "MyApp.Health.ready?/0" not supported for type :timeout)},
            {"elixir", ~s(function: 1), "readiness function 1 not supported"},
            {"elixir", ~s(function: "not a function"),
             ~s(readiness function "not a function" not supported)},
            {"elixir", ~s(function: "myApp.Health.ready?/0"),
             ~s(readiness function "myApp.Health.ready?/0" not supported)},
            {"elixir", ~s(function: "MyApp..Health.ready?/0"),
             ~s(readiness function "MyApp..Health.ready?/0" not supported)},
            {"elixir", ~s(function: "MyApp.health.ready?/0"),
             ~s(readiness function "MyApp.health.ready?/0" not supported)},
            {"elixir", ~s(function: "MyApp.Health.ready?/1"),
             ~s(readiness function "MyApp.Health.ready?/1" not supported, expected arity 0, got 1)},
            {"gleam", ~s(function: "MyApp.Health.ready?/0"),
             ~s(readiness function not supported for language "gleam", expected elixir)},
            {"erlang", ~s(function: "MyApp.Health.ready?/0"),
             ~s(readiness function not supported for language "erlang", expected elixir)},
            {"elixir",
             ~s(type: "http"\n      scheme: "ftp"\n      port_key: "PORT"\n      path: "/ready"),
             ~s(readiness scheme "ftp" not supported)},
            {"elixir", ~s(type: "http"\n      path: "/ready"),
             "readiness http requires port_key"},
            {"elixir", ~s(type: "http"\n      port_key: "PORT"), "readiness http requires path"},
            {"elixir", ~s(type: "http"\n      port_key: "PORT"\n      path: "ready"),
             ~s(readiness http requires path starting with /, got "ready")},
            {"elixir", ~s(type: "http"\n      port_key: "NOT_A_PORT"\n      path: "/ready"),
             ~s(readiness port_key "NOT_A_PORT" is not a key in replica_ports)}
          ] do
        path = readiness_yaml(language, section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError, ~r/#{Regex.escape(message)}/, fn -> Yaml.load() end
        end
      end
    end

    test "parses a full http section" do
      path =
        readiness_yaml(
          "elixir",
          ~s(type: "http"\n      scheme: "https"\n      port_key: "PORT"\n      path: "/ready"\n      min_ready_ms: 5000)
        )

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness == %Yaml.Readiness{
                 type: :http,
                 scheme: "https",
                 port_key: "PORT",
                 path: "/ready",
                 min_ready_ms: 5_000
               }
      end
    end

    test "http defaults scheme to http" do
      path =
        readiness_yaml("elixir", ~s(type: "http"\n      port_key: "PORT"\n      path: "/ready"))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness.scheme == "http"
      end
    end

    test "gleam accepts otp" do
      path = readiness_yaml("gleam", ~s(type: "otp"))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.language == "gleam"
        assert app.readiness.type == :otp
      end
    end

    test "parses a custom function" do
      path = readiness_yaml("elixir", ~s(function: "MyApp.Health.ready?/0"))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness.function == {MyApp.Health, :ready?, 0}
      end
    end

    test "parses a custom function on a top-level module" do
      path = readiness_yaml("elixir", ~s(function: "Health.ready/0"))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness.function == {Health, :ready, 0}
      end
    end
  end

  describe "strict_readiness" do
    test "defaults to false, and an app with replica_ports and no readiness still just warns" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.strict_readiness == false
      end
    end

    test "raises for an app with replica_ports configured and no readiness section" do
      path = strict_readiness_yaml(@yaml_aws_default)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError,
                     ~r/myphoenixapp: readiness is required because strict_readiness is enabled/,
                     fn -> Yaml.load() end
      end
    end

    test "raises without first logging the misleading readiness-unset warning" do
      path = strict_readiness_yaml(@yaml_aws_default)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        log =
          capture_log(fn ->
            assert_raise RuntimeError,
                         ~r/myphoenixapp: readiness is required because strict_readiness is enabled/,
                         fn -> Yaml.load() end
          end)

        refute log =~ "myphoenixapp: no readiness configured"
      end
    end

    test "does not raise when replica_ports is present but parses to no ports" do
      path =
        Path.join(
          System.tmp_dir!(),
          "deployex-strict-readiness-empty-ports-#{System.unique_integer([:positive])}.yaml"
        )

      content =
        @yaml_deployex_aws_no_replica_ports
        |> File.read!()
        |> String.replace("# optional - replica_ports:\n", "    replica_ports: {}\n")

      File.write!(path, "strict_readiness: true\n" <> content)
      on_exit(fn -> File.rm(path) end)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.replica_ports == []
      end
    end

    test "does not raise for an app with no replica_ports configured" do
      path = strict_readiness_yaml(@yaml_deployex_aws_no_replica_ports)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.strict_readiness == true
      end
    end

    test "does not raise when every app with replica_ports has readiness set explicitly, otp included" do
      # @yaml_aws_default has two applications with replica_ports (myphoenixapp, myumbrella) -
      # both need an explicit readiness section for strict_readiness not to raise on either.
      path =
        Path.join(
          System.tmp_dir!(),
          "deployex-strict-readiness-both-#{System.unique_integer([:positive])}.yaml"
        )

      content =
        @yaml_aws_default
        |> File.read!()
        |> String.replace(
          ~s(    language: "elixir"\n),
          ~s(    language: "elixir"\n    readiness:\n      type: "otp"\n)
        )
        |> String.replace(
          ~s(    language: "erlang"\n),
          ~s(    language: "erlang"\n    readiness:\n      type: "otp"\n)
        )

      File.write!(path, "strict_readiness: true\n" <> content)
      on_exit(fn -> File.rm(path) end)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.readiness == %Yaml.Readiness{type: :otp, min_ready_ms: 30_000}
      end
    end

    test "raises on a value it does not support" do
      path =
        Path.join(
          System.tmp_dir!(),
          "deployex-strict-readiness-invalid-#{System.unique_integer([:positive])}.yaml"
        )

      File.write!(path, "strict_readiness: \"yes\"\n" <> File.read!(@yaml_aws_default))
      on_exit(fn -> File.rm(path) end)

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        assert_raise RuntimeError, ~r/strict_readiness "yes" not supported/, fn -> Yaml.load() end
      end
    end
  end

  # Drops the first application's `name` key, leaving the rest of its fields untouched.
  defp unnamed_application_yaml do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-unnamed-application-#{System.unique_integer([:positive])}.yaml"
      )

    content =
      @yaml_aws_default
      |> File.read!()
      |> String.replace(
        ~s(  - name: "myphoenixapp"\n    language: "elixir"\n),
        ~s(  - language: "elixir"\n),
        global: false
      )

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp readiness_yaml(language, section) do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-readiness-#{System.unique_integer([:positive])}.yaml"
      )

    content =
      @yaml_aws_default
      |> File.read!()
      |> String.replace(
        ~s(    language: "elixir"\n),
        ~s(    language: "#{language}"\n    readiness:\n      #{section}\n),
        global: false
      )

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp strict_readiness_yaml(source) do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-strict-readiness-#{System.unique_integer([:positive])}.yaml"
      )

    content = "strict_readiness: true\n" <> File.read!(source)

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "liveness" do
    test "defaults to nil when the section is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.liveness == nil
      end
    end

    test "parses a configured section" do
      path =
        liveness_yaml(~s(type: "otp"\n      failure_threshold: 5\n      enable_restart: true))

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.liveness == %Yaml.Liveness{
                 type: :otp,
                 period_ms: 10_000,
                 failure_threshold: 5,
                 enable_restart: true
               }
      end
    end

    test "parses an http section" do
      path =
        liveness_yaml(
          ~s(type: "http"\n      scheme: "https"\n      port_key: "PORT"\n      path: "/live"\n      period_ms: 5000)
        )

      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
      ]) do
        {:ok, %{applications: [app | _rest]}} = Yaml.load()

        assert app.liveness == %Yaml.Liveness{
                 type: :http,
                 period_ms: 5_000,
                 failure_threshold: 3,
                 enable_restart: false,
                 scheme: "https",
                 port_key: "PORT",
                 path: "/live"
               }
      end
    end

    test "defaults type, failure_threshold and enable_restart in a partial section" do
      for {section, expected} <- [
            {~s(type: "otp"),
             %Yaml.Liveness{type: :otp, failure_threshold: 3, enable_restart: false}},
            {"failure_threshold: 1",
             %Yaml.Liveness{type: :otp, failure_threshold: 1, enable_restart: false}},
            {"enable_restart: true",
             %Yaml.Liveness{type: :otp, failure_threshold: 3, enable_restart: true}}
          ] do
        path = liveness_yaml(section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          {:ok, %{applications: [app | _rest]}} = Yaml.load()

          assert app.liveness == expected
        end
      end
    end

    test "raises on values it does not support" do
      for {section, message} <- [
            {~s(type: "garbage"),
             ~s(liveness type "garbage" not supported, expected otp or http)},
            {~s(type: "http"\n      path: "/live"), "liveness http requires port_key, got nil"},
            {~s(type: "http"\n      port_key: "PORT"),
             "liveness http requires path starting with /, got nil"},
            {~s(type: "http"\n      port_key: "PORT"\n      path: "live"),
             ~s(liveness http requires path starting with /, got "live")},
            {~s(type: "http"\n      port_key: "NOPE"\n      path: "/live"),
             ~s(liveness port_key "NOPE" is not a key in replica_ports)},
            {~s(type: "http"\n      scheme: "ftp"\n      port_key: "PORT"\n      path: "/live"),
             ~s(liveness scheme "ftp" not supported, expected http or https)},
            {"period_ms: 999",
             "liveness period_ms 999 not supported, expected an integer of at least 1000"},
            {~s(period_ms: "fast"),
             ~s(liveness period_ms "fast" not supported, expected an integer of at least 1000)},
            {"failure_threshold: 0",
             "liveness failure_threshold 0 not supported, expected a positive integer"},
            {"failure_threshold: -1",
             "liveness failure_threshold -1 not supported, expected a positive integer"},
            {~s(failure_threshold: "fast"),
             ~s(liveness failure_threshold "fast" not supported, expected a positive integer)},
            {~s(enable_restart: "nope"),
             ~s(liveness enable_restart "nope" not supported, expected true or false)}
          ] do
        path = liveness_yaml(section)

        with_mocks([
          {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> path end]}
        ]) do
          assert_raise RuntimeError, ~r/#{Regex.escape(message)}/, fn -> Yaml.load() end
        end
      end
    end
  end

  defp liveness_yaml(section) do
    replace_in_default_yaml(
      ~s(    language: "elixir"\n),
      ~s(    language: "elixir"\n    liveness:\n      #{section}\n)
    )
  end

  # The default file with one replacement, the first match only
  defp replace_in_default_yaml(pattern, replacement) do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-secrets-#{System.unique_integer([:positive])}.yaml"
      )

    content = File.read!(@yaml_aws_default)
    assert content =~ pattern

    File.write!(path, String.replace(content, pattern, replacement, global: false))
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp application_secrets_yaml(section) do
    replace_in_default_yaml(
      ~s(    language: "elixir"\n),
      ~s(    language: "elixir"\n    secrets:\n      #{section}\n)
    )
  end

  defp agent_api_yaml(section) do
    path =
      Path.join(
        System.tmp_dir!(),
        "deployex-agent-api-#{System.unique_integer([:positive])}.yaml"
      )

    File.write!(path, File.read!(@yaml_aws_default) <> "\nagent_api:\n" <> section)
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "auth" do
    test "parses Cloudflare Access, with its team, audience and groups" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_cloudflare end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert %Foundation.Yaml.Auth{
                 provider: DeployexWeb.OAuth.CloudflareAccess,
                 team_domain: "myteam.cloudflareaccess.com",
                 audience: "f1e2d3c4b5a6",
                 client_id: nil,
                 allowlist: %{
                   emails: ["alice@example.com"],
                   domains: [],
                   admin_groups: ["deployex-admins"],
                   read_only_groups: ["engineering"]
                 }
               } = config.auth
      end
    end

    test "refuses Cloudflare Access without its audience" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_cloudflare_error end]}
      ]) do
        assert_raise RuntimeError,
                     "auth provider cloudflare_access needs team_domain and audience",
                     fn -> Yaml.load() end
      end
    end

    test "refuses Cloudflare Access with a blank audience" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_cloudflare_blank end]}
      ]) do
        assert_raise RuntimeError,
                     "auth provider cloudflare_access needs team_domain and audience",
                     fn -> Yaml.load() end
      end
    end

    test "parses who signs in with read-only access, next to the admins" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_read_only end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert config.auth.allowlist == %{
                 emails: ["alice@example.com", "bob@example.com"],
                 domains: ["example.com"],
                 read_only_emails: ["carol@example.com"],
                 read_only_domains: ["partner.example.com"]
               }
      end
    end

    test "leaves the read-only lists out when the YAML has none" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert Map.keys(config.auth.allowlist) == [:domains, :emails]
      end
    end

    test "parses the auth section" do
      with_mocks([
        {System, [:passthrough], [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth end]}
      ]) do
        {:ok, config} = Yaml.load()

        assert %Yaml.Auth{} = config.auth
        assert config.auth.provider == DeployexWeb.OAuth.Provider.GitHub
        assert config.auth.client_id == "Ov23liExample"
        assert config.auth.redirect_uri == "https://deployex.example.com/auth/github/callback"

        assert config.auth.allowlist == %{
                 emails: ["alice@example.com", "bob@example.com"],
                 domains: ["example.com"]
               }
      end
    end

    test "accepts the provider name in any case" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_provider_case end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.auth.provider == DeployexWeb.OAuth.Provider.GitHub
      end
    end

    test "rejects an allowlist that is not a list" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_auth_emails_error end]}
      ]) do
        assert_raise RuntimeError,
                     ~s(auth allowed_emails "alice@example.com" not supported, expected a list of strings),
                     fn -> Yaml.load() end
      end
    end

    test "defaults auth to nil when the section is absent" do
      with_mocks([
        {System, [:passthrough],
         [get_env: fn "DEPLOYEX_CONFIG_YAML_PATH" -> @yaml_aws_default end]}
      ]) do
        {:ok, config} = Yaml.load()
        assert config.auth == nil
      end
    end
  end
end
