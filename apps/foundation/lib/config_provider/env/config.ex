defmodule Foundation.ConfigProvider.Env.Config do
  @moduledoc """
  https://hexdocs.pm/elixir/main/Config.Provider.html

  The DeployEx runtime configuration will be provided by a YAML file
  and can be changed without new deployments
  """
  @behaviour Config.Provider

  alias Foundation.Yaml

  require Logger

  @impl Config.Provider
  def init(_path), do: []

  @doc """
  load/2.

  Args:
    - config is the current config
    - opts is just the return value of init/1.

  Calls out to read, parse and apply the configurations defined in the YAML file.

  Raises when the YAML file is missing, unset, or fails to load: DeployEx has no
  usable configuration without it, and later config providers (notably
  `Foundation.ConfigProvider.Secrets.Manager`) depend on keys this one sets.
  """
  @impl Config.Provider
  # credo:disable-for-lines:1
  def load(config, _opts) do
    Logger.info("[Config Provider] Loading configuration from Yaml file")

    case Yaml.load() do
      {:ok, yaml_config} ->
        # Foundation Config
        updated_config = [
          foundation: [
            {:env, yaml_config.account_name},
            {:applications, yaml_config.applications},
            {:config_checksum, yaml_config.config_checksum},
            {:monitoring, yaml_config.monitoring},
            {:notifications, yaml_config.notifications},
            {:logs_retention_time_ms, yaml_config.logs_retention_time_ms},
            {:releases_retention, yaml_config.releases_retention},
            {:install_path, yaml_config.install_path},
            {:var_path, yaml_config.var_path},
            {:log_path, yaml_config.log_path},
            {:monitored_app_log_path, yaml_config.monitored_app_log_path}
          ]
        ]

        # AWS Config
        updated_config =
          if yaml_config.aws_region do
            Keyword.merge(updated_config, ex_aws: [{:region, yaml_config.aws_region}])
          else
            updated_config
          end

        # Self-Upgrade Config
        self_upgrade = yaml_config.self_upgrade

        updated_config =
          if self_upgrade.enabled do
            Config.Reader.merge(updated_config,
              deployer: [
                {Deployer.SelfUpgrade,
                 [
                   enabled: true,
                   interval_ms: self_upgrade.interval_ms,
                   dist_base_url: self_upgrade.dist_base_url,
                   script: self_upgrade.installer_script
                 ]},
                {Deployer.SelfUpgrade.Source,
                 [adapter: self_upgrade_source_adapter(self_upgrade.source)]}
              ]
            )
          else
            updated_config
          end

        # Endpoint Config. url is the public address, http is the listen port.
        endpoint_opts =
          [url: endpoint_url(yaml_config), http: [port: yaml_config.port]]
          |> maybe_put(:check_origin, yaml_config.check_origin)

        updated_config =
          Config.Reader.merge(updated_config,
            deployex_web: [{DeployexWeb.Endpoint, endpoint_opts}]
          )

        # Telemetry Config
        updated_config =
          Config.Reader.merge(updated_config,
            observer_web: [{:data_retention_period, yaml_config.metrics_retention_time_ms}]
          )

        # GCP Config (Goth)
        updated_config =
          if yaml_config.google_credentials do
            Config.Reader.merge(updated_config,
              goth: [{:file_credentials, yaml_config.google_credentials}]
            )
          else
            updated_config
          end

        # Azure Config
        updated_config =
          if yaml_config.azure_storage_account do
            Config.Reader.merge(updated_config,
              deployer: [
                {Deployer.Release.AzureStorage,
                 [
                   account: yaml_config.azure_storage_account,
                   account_key_path: yaml_config.azure_storage_account_key_path
                 ]}
              ]
            )
          else
            updated_config
          end

        # Release Config
        updated_config =
          Config.Reader.merge(updated_config,
            deployer: [
              {Deployer.Release,
               [
                 {:adapter, yaml_config.release_adapter},
                 {:bucket, yaml_config.release_bucket}
               ]}
            ]
          )

        # The output of the applications on the output of DeployEx too, for a container.
        # Only set when it is on, the default is in the code that reads it.
        updated_config =
          if yaml_config.monitored_app_log_stdout do
            Config.Reader.merge(updated_config, foundation: [monitored_app_log_stdout: true])
          else
            updated_config
          end

        # The logs of DeployEx as JSON. Only set when it is not text, which is the default
        # of the code that reads it, see Foundation.LogFormat.
        updated_config =
          if yaml_config.log_format == "text" do
            updated_config
          else
            Config.Reader.merge(updated_config, foundation: [log_format: yaml_config.log_format])
          end

        # Where the other DeployEx nodes are found. Only set when the YAML has it, see
        # Foundation.Peers.
        updated_config =
          if yaml_config.peers_dns_query do
            Config.Reader.merge(updated_config,
              foundation: [peers_dns_query: yaml_config.peers_dns_query]
            )
          else
            updated_config
          end

        # GitHub release check. Without the key, the release config stays.
        updated_config =
          case yaml_config.enable_release_check do
            nil ->
              updated_config

            enabled ->
              Config.Reader.merge(updated_config,
                deployer: [{Deployer.Github.Release, [enabled: enabled]}]
              )
          end

        # Secrets Config
        updated_config =
          Config.Reader.merge(updated_config,
            foundation: [
              {Foundation.ConfigProvider.Secrets.Manager,
               [
                 {:adapter, yaml_config.secrets_adapter},
                 {:path, yaml_config.secrets_path}
               ]}
            ]
          )

        # Auth (OAuth) Config. The client_secret is added later by the secrets
        # provider, not here.
        updated_config =
          if yaml_config.auth do
            Config.Reader.merge(updated_config,
              deployex_web: [
                {DeployexWeb.OAuth,
                 [
                   provider: yaml_config.auth.provider,
                   client_id: yaml_config.auth.client_id,
                   redirect_uri: yaml_config.auth.redirect_uri,
                   team_domain: yaml_config.auth.team_domain,
                   audience: yaml_config.auth.audience,
                   allowlist: yaml_config.auth.allowlist
                 ]}
              ]
            )
          else
            updated_config
          end

        # Agent API Config. Without enabled: true the listener stays off.
        agent_api = yaml_config.agent_api

        updated_config =
          if agent_api.enabled do
            Config.Reader.merge(updated_config,
              deployex_web: [{DeployexWeb.AgentApi.Endpoint, agent_api_endpoint_opts(agent_api)}]
            )
          else
            updated_config
          end

        # NOTE: Merge original config with the constructed config from yaml file
        Config.Reader.merge(config, updated_config)

      {:error, :not_found} ->
        raise """
        DEPLOYEX_CONFIG_YAML_PATH is not set. DeployEx requires it to point to a \
        deployex.yaml configuration file and cannot start without it.
        """

      {:error, reason} ->
        raise """
        Could not load the DeployEx YAML configuration file: #{inspect(reason)}
        """
    end
  end

  # Phoenix does not derive the url port from the scheme, so set both. Without a
  # scheme the release config (https on 443) stays.
  defp endpoint_url(%Yaml{scheme: "https"} = yaml_config),
    do: [host: yaml_config.hostname, scheme: "https", port: 443]

  defp endpoint_url(%Yaml{scheme: "http"} = yaml_config),
    do: [host: yaml_config.hostname, scheme: "http", port: 80]

  defp endpoint_url(yaml_config), do: [host: yaml_config.hostname]

  # With TLS, http is turned off so the port serves only HTTPS. A missing file stops the boot
  # here with the section name, not later in the listener.
  defp agent_api_endpoint_opts(%Yaml.AgentApi{certfile: nil, port: port}),
    do: [server: true, http: [port: port]]

  defp agent_api_endpoint_opts(%Yaml.AgentApi{} = agent_api) do
    Enum.each([certfile: agent_api.certfile, keyfile: agent_api.keyfile], fn {key, path} ->
      unless File.exists?(path), do: raise("agent_api #{key} #{path} not found")
    end)

    [
      server: true,
      http: false,
      https: [
        ip: {0, 0, 0, 0, 0, 0, 0, 0},
        port: agent_api.port,
        certfile: agent_api.certfile,
        keyfile: agent_api.keyfile
      ]
    ]
  end

  # Adds key only when the value is not nil, so an absent yaml value keeps the
  # existing (Phoenix default) config instead of overriding it with nil.
  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  # NOTE: these are only used as config keys/values (atoms), never aliased or called
  #       directly, to avoid a foundation -> deployer compile-time dependency.
  defp self_upgrade_source_adapter("aws"), do: Deployer.SelfUpgrade.Source.Aws
  defp self_upgrade_source_adapter("gcp"), do: Deployer.SelfUpgrade.Source.Gcp
  defp self_upgrade_source_adapter(_source), do: Deployer.SelfUpgrade.Source.Local
end
