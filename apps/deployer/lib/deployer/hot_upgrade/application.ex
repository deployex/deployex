defmodule Deployer.HotUpgrade.Application do
  @moduledoc """
  This module will provide functions to update the application based on the appup.

  For a hotupgrade to happen, a few steps need to be followed:
  1. Ensure that .appup files are available. These files are generated during the release process
     when updating from an older version. Deployer was designed to consume appup files generated
     by these libraries:
       a. [Jellyfish](https://github.com/deployex/jellyfish) (For Elixir apps)
       a. [rebar3_jellyfish_plugin](https://github.com/deployex/rebar3_jellyfish_plugin) (For Erlang apps)

     Both write the same `jellyfish.json` sidecar file next to every `.appup` they generate, so
     this module checks for hot-upgrade support the same way regardless of language: see
     `check_jellyfish_files/3`. A bare `.appup` with no `jellyfish.json` next to it is not trusted
     on its own, a dependency can ship one for unrelated reasons.

  2. During deployment, the release app-new-version.tar.gz is copied to a directory named
     after the version under the current/releases folder, for example:
     /var/lib/deployex/service/{myapp}/{sname}/current/releases/{new-version}/app-new-version.tar.gz

  3. A sequence of commands is executed by this module:
       a. Unpack a release using release_handler:unpack_release
       b. Create a relup file using systools:make_relup
       c. Check Install release using release_handler:check_install_release
         i. Request via RPC to run ConfigProvider and Runtime and resolve the config (Only Elixir)
         ii. Add a hook to the relup that applies that config during the install (Only Elixir)
       d. Install the release using release_handler:install_release
       e. Make the release permanent using release_handler:make_permanent

    Note that only upgrades are permitted in this project, and in the event of
     failure, the system will revert to a full deployment.

  4. ATTENTION:
     For Elixir applications, `runtime.exs` and the Config Providers only execute when the
     application boots, never during a hot upgrade. Worse, `release_handler` actively undoes
     their result: `change_appl_data/3` rebuilds the environment of EVERY loaded application
     from the build time sys.config, so everything `runtime.exs` produced is gone the moment
     the release is installed.

     This module therefore resolves that configuration itself over the RPC channel and applies
     it with `:application.set_env/2`, the primitive `Config.Provider` uses on a cold start
     through `Application.put_all_env/2`.

     Writing the resolved configuration back into sys.config, which is what this module used
     to do, only works for values `:file.consult/1` can read back. A resolved configuration can
     hold values with no textual term syntax, such as the closure in
     `customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]`
     for an Ecto Repo. That is printed as `#Fun<...>`, the file stops parsing, and OTP does not
     report it: `change_appl_data/3` falls back to an empty config and every application
     silently reverts to its compile time environment while the upgrade reports success.

     sys.config is now only read. The configuration is applied by a hook spliced into the relup
     (see `install_runtime_config_hook/2`), which runs inside `install_release/2` right after
     the environment has been reset and before any `suspend` or `code_change` observes it.

     What that means for a configuration change between versions:

     * A changed or removed key is picked up. `change_appl_data/3` calls `del_env/1` before
       `add_env/2`, rebuilding the environment of each application from the new `.app` file and
       the new build time sys.config, and `change_application_data/2` replaces `conf_data`
       rather than merging it. So a key deleted in the new version does not survive, not even
       through the `persistent: true` used here, and the hook only adds back what the new
       version actually resolves.

     * A changed `runtime.exs` is picked up, since the new version's sys.config points the
       `Config.Reader` provider at the new version's file, which `unpack_release/1` has already
       written to disk. It is evaluated by the code the running node has loaded, so it must not
       depend on modules or language features that only arrive with the new release.

     * `config_change/3` can be called even when no configuration changed. `release_handler`
       only calls it for an application whose environment differs after the relup has run, so
       for a release that asks for it the hook also sets `:deployex_config_change` to the
       version being installed (see `add_config_change_marker/2`). It is the one place a
       monitored application can react to having been hot upgraded, for instance to reload
       what it cached at boot.

     * A changed Config Provider is NOT picked up. The provider modules execute over RPC on the
       running node, which is still on the old version - `install_release/2` has not run yet.
       The old implementation is what resolves the configuration, so a fix to a provider only
       takes effect after a full deployment has made it the running version.

  References:

  * https://learnyousomeerlang.com/relups
  * https://www.erlang.org/doc/system/appup_cookbook.html
  * https://github.com/deployex/rebar3_jellyfish_plugin
  * https://github.com/deployex/jellyfish
  * https://rebar3.org/docs/deployment/releases/
  * https://rebar3.org/docs/configuration/plugins/
  * https://github.com/erlware/relx/blob/main/priv/templates/install_upgrade_escript
  * https://github.com/bitwalker/distillery (elixir oriented)
  * https://github.com/ausimian/castle/blob/main/lib/castle.ex (elixir oriented)
  """

  use GenServer
  require Logger

  @rpc_timeout 60_000
  # install_release/2 also runs the instructions of Jobs and Pipelines, which wait up to 65
  # seconds: 20 for the jobs, and 5, 30 and 10 to find, stop and start the pipelines
  @install_timeout @rpc_timeout + 65_000
  @execute_timeout 300_000
  @check_timeout 300_000
  @behaviour Deployer.HotUpgrade.Adapter
  @events_topic "deployex::hotupgrade::events"
  @runtime_config_key {:deployex, :runtime_config}

  # The code the relup hook evaluates, which reads the key above
  @runtime_config_hook_path Path.expand("../../../priv/relup/runtime_config.erl", __DIR__)
  @external_resource @runtime_config_hook_path
  {:ok, tokens, _end} =
    @runtime_config_hook_path |> File.read!() |> String.to_charlist() |> :erl_scan.string()

  {:ok, forms} = :erl_parse.parse_exprs(tokens)
  @runtime_config_hook_forms forms
  @config_change_key :deployex_config_change
  # The run of each application, now or the last one, for a page that opens in the middle of it
  @progress_table :deployer_hot_upgrade_progress

  alias Deployer.HotUpgrade.Appup
  alias Deployer.HotUpgrade.Check
  alias Deployer.HotUpgrade.Execute
  alias Deployer.HotUpgrade.Jellyfish
  alias Deployer.HotUpgrade.Jobs
  alias Deployer.HotUpgrade.Pipelines
  alias Deployer.HotUpgrade.Progress
  alias Deployer.HotUpgrade.Protocols
  alias Deployer.HotUpgrade.Relup
  alias Deployer.HotUpgrade.VersionUpdate
  alias Foundation.Rpc

  @typedoc """
  The configuration produced by `runtime.exs` and the Config Providers of the version being
  installed. Same shape as sys.config itself: `[{app, [{key, value}]}]`.
  """
  @type runtime_config :: [{app :: atom(), env :: keyword()}]

  def start_link(args) do
    GenServer.start_link(__MODULE__, args, name: __MODULE__)
  end

  @impl GenServer
  def init(_args) do
    Logger.info("Initializing HotUpgrade server")

    ensure_progress_table()

    {:ok, %{}}
  end

  # The table holds the live state and messages of whichever hot upgrade is running right
  # now, there is no source to rebuild it from but itself. An upgrade that changes the
  # shape of Progress also changes this module, and starts writing and reading the new
  # shape from then on; what is already in the table keeps the shape the run it belongs
  # to was started with
  @impl GenServer
  def code_change(_old_vsn, state, _extra), do: {:ok, state}

  @impl GenServer
  def handle_call({:check, %Check{name: name} = params}, _from, state) do
    # A check that waited here behind a run would delete the release directory it has still to make permanent
    response =
      with :ok <- ensure_not_running(name) do
        do_check(params)
      end

    {:reply, response, state}
  end

  def handle_call({:execute, params}, _from, state) do
    response = do_execute(params)
    {:reply, response, state}
  end

  @impl GenServer
  def handle_cast({:execute, params}, state) do
    do_execute(params)
    {:noreply, state}
  end

  @impl GenServer
  def handle_info({:make_permanent, params}, state) do
    :ok = notify_make_permanent(false, params)

    case permfy(%{params | make_permanent_async: false}) do
      :ok ->
        notify_complete_ok(params)

        apply_after_async_make_permanent(params.after_async_make_permanent)

      reason ->
        notify_error(params, reason)
    end

    {:noreply, state}
  end

  # The callback is an MFA rather than a function, and it is applied rather than called, so
  # it resolves to whatever version of the module is loaded now. install_release has already
  # swapped this release in by the time it runs, and a function captured by the previous
  # version raises BadFunctionError, killing this process with the work still undone
  defp apply_after_async_make_permanent(nil), do: :ok

  defp apply_after_async_make_permanent({module, function, args}) do
    apply(module, function, args)
  rescue
    error ->
      # The upgrade itself is finished and permanent at this point, whatever this was meant
      # to record must not undo that
      Logger.error(
        "Error while running the after make permanent callback, reason: #{inspect(error)}"
      )

      :ok
  end

  # NOTE: One possible improvement for these functions is to use a
  #       decremental timeout, where the timeout value is updated
  #       progressively. Once it reaches @execute_timeout, it should
  #       raise a timeout error instead of triggering multiple timeouts.
  @impl Deployer.HotUpgrade.Adapter
  def execute(%Execute{sync_execution: true} = params) do
    GenServer.call(__MODULE__, {:execute, params}, @execute_timeout)
  end

  def execute(%Execute{sync_execution: false} = params) do
    GenServer.cast(__MODULE__, {:execute, params})
  end

  @impl Deployer.HotUpgrade.Adapter
  def check(%Check{} = params) do
    GenServer.call(__MODULE__, {:check, params}, @check_timeout)
  end

  ### ==========================================================================
  ### Private and serialized functions
  ### ==========================================================================

  def do_execute(%Execute{from_version: from_version, to_version: to_version})
      when is_nil(from_version) or is_nil(to_version),
      do: {:error, :invalid_version}

  def do_execute(%Execute{from_version: from_version, to_version: to_version} = data)
      when is_binary(from_version) or is_binary(to_version) do
    do_execute(%{
      data
      | from_version: from_version |> to_charlist,
        to_version: to_version |> to_charlist
    })
  end

  def do_execute(%Execute{} = data) do
    start_progress(data)
    notify_progress(data, "Starting upgrade for #{data.sname}...")

    with {:ok, node} <- connect(data.node),
         :ok <- prepare_release(data) do
      install(data, node)
    else
      {:error, reason} = error ->
        report_failure(data, error)
        {:error, not_installed(reason)}
    end
  end

  # A node that is down, stopping or not answering says nothing about the new release, so it
  # is reported apart from a release that failed, which the engine worker ghosts. A call that ran
  # and raised, {:badrpc, {:EXIT, _}}, still counts as a failed release
  defp not_installed(reason) do
    if unreachable?(reason), do: {:unreachable, reason}, else: {:not_installed, reason}
  end

  defp unreachable?(:not_connecting), do: true
  # A node that stops during a release_handler call answers with the exit of that call
  defp unreachable?({:badrpc, {:EXIT, {reason, {:gen_server, :call, _}}}}), do: stopping?(reason)
  defp unreachable?({:badrpc, reason}), do: reason in [:nodedown, :timeout]
  defp unreachable?({:stash_failed, reason}), do: unreachable?(reason)
  defp unreachable?({:config_provider_failed, _module, reason}), do: unreachable?(reason)
  defp unreachable?(_reason), do: false

  defp stopping?(reason) when reason in [:noproc, :shutdown, :killed, :normal], do: true
  defp stopping?({:shutdown, _}), do: true
  defp stopping?(_reason), do: false

  # Everything here only writes files and builds the relup, the running node is never
  # touched. Failing at any of these steps leaves it running exactly the code it had, which
  # is what the caller is told through {:error, {:not_installed, reason}}, or through
  # {:error, {:unreachable, reason}} when the node is down or does not answer
  defp prepare_release(%Execute{} = data) do
    with :ok <- notify_progress(data, "Unpacking release"),
         :ok <- unpack_release(data),
         :ok <- notify_progress(data, "Creating relup file"),
         :ok <- make_relup(data),
         :ok <- notify_progress(data, "Checking release can be installed"),
         :ok <- check_install_release(data),
         :ok <- notify_progress(data, "Resolving the runtime configuration"),
         {:ok, runtime_config} <- resolve_runtime_config(data),
         runtime_config = add_config_change_marker(data, runtime_config),
         :ok <- notify_progress(data, "Adding the runtime configuration to the relup"),
         :ok <- install_runtime_config_hook(data, runtime_config),
         :ok <- notify_progress(data, "Adding the protocol reload to the relup"),
         :ok <- Protocols.add_to_relup(data),
         :ok <- notify_progress(data, "Adding the version update to the relup"),
         :ok <- VersionUpdate.add_to_relup(data),
         :ok <- notify_progress(data, "Adding the pipeline and job handling to the relup"),
         :ok <- Pipelines.add_to_relup(data),
         # Added last, so the jobs are paused before and resumed after everything else
         :ok <- Jobs.add_to_relup(data) do
      # What is on disk now is what install_release/2 runs, so this is the one to keep
      :ok = Relup.save(data)
      Appup.save(data)
    end
  end

  # From install_release on the node is running the new code, so a failure has already
  # changed it and the previous version can no longer be assumed to be in place
  defp install(%Execute{from_version: from_version, to_version: to_version} = data, node) do
    with :ok <- notify_progress(data, "Installing release"),
         :ok <- install_release(data),
         :ok <- Protocols.record(data),
         :ok <- VersionUpdate.record(data),
         :ok <- Pipelines.record(data),
         :ok <- Jobs.record(data),
         :ok <- notify_make_permanent(data.make_permanent_async, data),
         :ok <- permfy(data),
         :ok <- prune_old_releases(data),
         :ok <- notify_complete_ok(data.make_permanent_async, data) do
      Logger.info(
        "Release upgrade executed with success at node: #{node} from: #{from_version} to: #{to_version}"
      )

      :ok
    else
      error ->
        report_failure(data, error)
        error
    end
  end

  defp report_failure(data, error) do
    # remove_unpacked_release/1 only acts while the release is still unpacked, so an error
    # after it was installed leaves it alone
    remove_unpacked_release(data)
    notify_error(data, error)
  end

  def do_check(%Check{from_version: from_version, to_version: to_version} = data)
      when is_binary(from_version) or is_binary(to_version) do
    do_check(%{
      data
      | from_version: from_version |> to_charlist,
        to_version: to_version |> to_charlist
    })
  end

  def do_check(
        %Check{
          name: name,
          language: language,
          current_path: current_path,
          new_path: new_path,
          download_path: download_path,
          from_version: from_version,
          to_version: to_version
        } = check
      )
      when language in ["elixir", "erlang"] do
    # NOTE: Single file for a single app, multiple files for an umbrella and/or
    # dependencies that were hot-upgraded alongside it. The glob is the same
    # for both languages: Jellyfish and rebar3_jellyfish_plugin write the same
    # jellyfish.json shape at the same lib/<app>-<vsn>/ebin/ location.
    jellyfish_files =
      "#{new_path}/lib/*-*/ebin/jellyfish.json"
      |> Path.wildcard()
      |> jellyfish_files_of_upgrade(check)

    with {:ok, jellyfish_info} <-
           check_jellyfish_files(jellyfish_files, from_version, to_version),
         :ok <- check_runtime(check) do
      {:ok, jellyfish_info}
    end
    |> case do
      {:ok, jellyfish_info} ->
        Logger.warning("HOT UPGRADE version DETECTED - #{inspect(jellyfish_info)}")

        # Copy binary to the release folder under the version directory
        dest_dir = "#{current_path}/releases/#{to_version}"

        File.rm_rf(dest_dir)

        File.mkdir_p!(dest_dir)

        File.cp!(download_path, "#{dest_dir}/#{name}.tar.gz")

        {:ok, %{check | deploy: :hot_upgrade, jellyfish_info: jellyfish_info}}

      {:error, reason} ->
        Logger.warning(
          "HOT UPGRADE version NOT DETECTED, full deployment required, reason: #{inspect(reason)}"
        )

        {:ok, %{check | deploy: :full_deployment}}
    end
  end

  def do_check(check) do
    Logger.warning("HOT UPGRADE version NOT SUPPORTED, full deployment required")

    {:ok, %{check | deploy: :full_deployment}}
  end

  ### ==========================================================================
  ### Callbacks implementation
  ### ==========================================================================

  @impl Deployer.HotUpgrade.Adapter
  def subscribe_events, do: Phoenix.PubSub.subscribe(Deployer.PubSub, @events_topic)

  @doc """
  The hot upgrade that runs now for the application, or its last one since this node started, nil when none
  ran. One run is kept per application, whatever instance it ran on.
  """
  @spec progress(name :: String.t()) :: Progress.t() | nil
  def progress(name) do
    with ref when ref != :undefined <- :ets.whereis(@progress_table),
         [{^name, progress}] <- :ets.lookup(@progress_table, name) do
      progress
    else
      _ -> nil
    end
  end

  @doc """
  Refuses a hot upgrade of the application while one runs.
  """
  @spec ensure_not_running(name :: String.t()) :: :ok | {:error, :in_progress}
  def ensure_not_running(name) do
    if Progress.running?(progress(name)) do
      Logger.warning("Hot upgrade refused for #{name}, a hot upgrade is in progress")
      {:error, :in_progress}
    else
      :ok
    end
  end

  @impl Deployer.HotUpgrade.Adapter
  def prepare_new_path(name, "erlang", to_version, new_path) do
    # The release already has its .appup and jellyfish.json in lib/<app>-<vsn>/ebin/, where
    # rebar3_jellyfish_plugin writes them at build time through a relx overlay. What is
    # left to do is to name the .rel file after the version, as release_handler expects.
    releases = "#{new_path}/releases"

    if File.exists?("#{releases}/#{name}.rel") do
      File.rename("#{releases}/#{name}.rel", "#{releases}/#{name}-#{to_version}.rel")
    end

    :ok
  end

  def prepare_new_path(_name, _language, _to_version, _new_path), do: :ok

  @impl Deployer.HotUpgrade.Adapter
  @spec connect(node()) :: {:error, :not_connecting} | {:ok, node()}
  def connect(node) do
    case Node.connect(node) do
      true ->
        {:ok, node}

      reason ->
        Logger.error(
          "Error while trying to connect with node: #{inspect(node)} reason: #{inspect(reason)}"
        )

        {:error, :not_connecting}
    end
  end

  ### ==========================================================================
  ### Public APIs
  ### ==========================================================================

  @spec check_app_up(binary(), charlist(), charlist()) ::
          :ok | {:error, :error_reading_file | :no_match_versions}
  def check_app_up(file_path, from_version, to_version) do
    match_version_upgrade? = fn list, from_version, to_version ->
      Enum.any?(list, fn
        {^to_version, [{^from_version, _}], [{^from_version, _}]} ->
          true

        _app_up ->
          false
      end)
    end

    with {:ok, app_up_list} <- :file.consult(file_path),
         true <- match_version_upgrade?.(app_up_list, from_version, to_version) do
      :ok
    else
      false ->
        {:error, :no_match_versions}

      reason ->
        Logger.error("Error while reading appup file, reason: #{inspect(reason)}")

        {:error, :error_reading_file}
    end
  end

  @spec unpack_release(Execute.t()) :: :ok | {:error, any()}
  def unpack_release(%Execute{node: node, name: name, to_version: to_version}) do
    release_link = "#{to_version}/#{name}" |> to_charlist

    case Rpc.call(node, :release_handler, :unpack_release, [release_link], @rpc_timeout) do
      {:ok, version} ->
        Logger.info("Unpacked successfully: #{inspect(version)}")
        :ok

      reason ->
        Logger.error(
          "Error while unpacking the release #{to_version}, reason: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  @spec make_relup(Execute.t()) :: :ok | {:error, any()}
  def make_relup(%Execute{node: node} = data) do
    case root_dir(node) do
      root when is_list(root) ->
        do_make_relup(data, root)

      error ->
        Logger.error("Could not read the root dir of node: #{node}, reason: #{inspect(error)}")
        {:error, error}
    end
  end

  defp do_make_relup(
         %Execute{
           node: node,
           name: name,
           language: language,
           current_path: current_path,
           from_version: from_version,
           to_version: to_version
         },
         root
       ) do
    # The .appup is already in lib/<app>-<vsn>/ebin/, where rebar3_jellyfish_plugin writes
    # it at build time. Only the .rel rename that rebar3/relx releases need is done here.
    add_version_to_rel_file = fn ->
      releases = "#{current_path}/releases"

      if File.exists?("#{releases}/#{name}.rel") do
        File.rename!("#{releases}/#{name}.rel", "#{releases}/#{name}-#{to_version}.rel")
      end
    end

    if language == "erlang" do
      add_version_to_rel_file.()
    end

    Rpc.call(
      node,
      :systools,
      :make_relup,
      [
        root ++ ~c"/releases/#{name}-" ++ to_version,
        [root ++ ~c"/releases/#{name}-" ++ from_version],
        [root ++ ~c"/releases/#{name}-" ++ from_version],
        [
          # NOTE: silent stops systools printing the reason to stdout, where it lands
          #       unprefixed and detached from the failure, and returns it instead. The
          #       relup file is still written, only noexec skips that
          :silent,
          {:path, [root ++ ~c"/lib/*/ebin"]},
          {:outdir, [root ++ ~c"/releases/" ++ to_version]}
        ]
      ],
      @rpc_timeout
    )
    |> case do
      {:ok, _relup, _module, []} ->
        :ok

      {:ok, _relup, module, warnings} ->
        Logger.warning("systools:make_relup warnings: #{format_systools(node, module, warnings)}")
        :ok

      {:error, module, error} ->
        Logger.error(
          "systools:make_relup failed for #{name} #{from_version} -> #{to_version}, " <>
            "reason: #{format_systools(node, module, error)}"
        )

        {:error, :make_relup}

      {:badrpc, _} = reason ->
        Logger.error("systools:make_relup failed, reason: #{inspect(reason)}")
        {:error, reason}

      reason ->
        Logger.error("systools:make_relup failed, reason: #{inspect(reason)}")
        {:error, :make_relup}
    end
  end

  @spec check_install_release(Execute.t()) :: :ok | {:error, any()}
  def check_install_release(%Execute{node: node, to_version: to_version}) do
    case Rpc.call(node, :release_handler, :check_install_release, [to_version], @rpc_timeout) do
      {:ok, _other, _desc} ->
        :ok

      {:error, reason} = result ->
        Logger.error("release_handler:check_install_release failed, reason: #{inspect(reason)}")
        result

      reason ->
        Logger.error("release_handler:check_install_release failed, reason: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @spec install_release(Execute.t()) :: :ok | {:error, any()}
  def install_release(%Execute{node: node, to_version: to_version}) do
    case Rpc.call(
           node,
           :release_handler,
           :install_release,
           [to_version, [{:update_paths, true}]],
           @install_timeout
         ) do
      {:ok, _, _} ->
        Logger.info("Installed Release: #{inspect(to_version)}")
        :ok

      {:error, reason} = result ->
        Logger.error("release_handler:install_release failed, reason: #{inspect(reason)}")
        result

      reason ->
        Logger.error("release_handler:install_release failed, reason: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @spec permfy(Execute.t()) :: :ok | {:error, any()}
  def permfy(%Execute{make_permanent_async: true} = params) do
    # NOTE: Self-upgrade limitation - permify must be executed in a separate sequence.
    #       When DeployEx upgrades itself, including permify in the main upgrade sequence
    #       causes the process to crash after successfully applying the changes. This occurs
    #       because the module itself was updated after the installation. The solution for this
    #       case is to run an async message, so when the module is called again, it will use
    #       the uploaded file
    #
    #       This issue does not occur with managed applications because DeployEx calls each
    #       upgrade step individually from an external process. When upgrading itself, the
    #       calling process is part of the system being upgraded, causing it to be terminated
    #       when permify triggers supervisor restarts.
    send(self(), {:make_permanent, params})
    :ok
  end

  def permfy(%Execute{
        node: node,
        name: name,
        language: language,
        current_path: current_path,
        to_version: to_version
      }) do
    case Rpc.call(node, :release_handler, :make_permanent, [to_version], @rpc_timeout) do
      :ok ->
        Logger.info("Made release permanent: #{to_version}")

        if language == "erlang" do
          File.cp!(
            "#{current_path}/bin/#{name}-#{to_version}",
            "#{current_path}/bin/#{name}"
          )
        end

        :ok

      reason ->
        Logger.error(
          "Error while trying to set a permanent version for #{to_version}, reason: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  @doc """
  Remove a release that was unpacked but never installed.

  `release_handler:unpack_release/1` registers the release before the upgrade continues,
  so a failure anywhere after it leaves the version behind with status `unpacked`. The
  next attempt at the same version then fails with `{:existing_release, version}` before
  it starts, and the files sitting in the release directory are the ones from the attempt
  that failed, which may not be the ones the next attempt intends to install.

  Only a release still marked `unpacked` is unregistered. Once it is `current` or
  `permanent` the code is in use, and `release_handler` refuses to touch a permanent
  release anyway.

  `release_handler:set_removed/1` is used rather than `remove_release/1`. The latter also
  deletes every library the removed release brought that no *other* release in `RELEASES`
  declares, and an Elixir release ships no `RELEASES` file, so `release_handler` invents an
  entry for the running release with an empty library list. Every library would then look
  unused, including the ones the running release needs, and `lib/` would be emptied under a
  node that keeps working only until it is restarted. `set_removed/1` unregisters the
  version and leaves the files alone, which is all that is needed for the version to be
  applied again.
  """
  @spec remove_unpacked_release(Execute.t()) :: :ok
  def remove_unpacked_release(%Execute{node: node, to_version: to_version}) do
    version = to_charlist(to_version)

    case List.keyfind(which_releases(node), version, 1) do
      {:unpacked, ^version} ->
        case Rpc.call(node, :release_handler, :set_removed, [version], @rpc_timeout) do
          :ok ->
            Logger.info(
              "Unregistered the unpacked release #{to_version} left by the failed upgrade, " <>
                "the version can be applied again"
            )

          reason ->
            Logger.error(
              "Error while removing the unpacked release #{to_version}, reason: #{inspect(reason)}"
            )
        end

      _ ->
        # Either never unpacked, or already installed and in use
        :ok
    end

    :ok
  end

  # A node that cannot be reached reports no releases, so a caller that reports a failure is
  # not taken down by it
  @spec which_releases(node()) :: list()
  def which_releases(node) do
    case Rpc.call(node, :release_handler, :which_releases, [], @rpc_timeout) do
      releases when is_list(releases) ->
        Enum.map(releases, fn {_name, version, _modules, status} -> {status, version} end)

      error ->
        Logger.error("Could not read the releases of node: #{node}, reason: #{inspect(error)}")
        []
    end
  end

  @doc """
  Remove the release directories, `.rel` files and libraries of versions outside the newest
  `releases_retention` releases (never fewer than the current and previous ones), and
  unregister those versions from `release_handler`.

  Files are removed directly: `release_handler:remove_release/1` empties `lib/` for an Elixir
  release, see `remove_unpacked_release/1`.
  """
  @spec prune_old_releases(Execute.t()) :: :ok
  # A DeployEx self-upgrade is not permanent yet on this path
  def prune_old_releases(%Execute{make_permanent_async: true}), do: :ok

  def prune_old_releases(%Execute{
        node: node,
        name: name,
        current_path: current_path,
        from_version: from_version,
        to_version: to_version
      }) do
    case which_releases(node) do
      [] ->
        Logger.warning("Skipping the release prune, the releases of node: #{node} are unknown")

      releases ->
        registered = MapSet.new(releases, fn {_status, version} -> to_string(version) end)

        installed =
          for {status, vsn} <- releases,
              status != :unpacked,
              into: MapSet.new(),
              do: to_string(vsn)

        keep_versions = versions_to_keep(current_path, installed, from_version, to_version)

        case kept_libs(current_path, name, keep_versions) do
          {:ok, keep_libs} -> prune_lib_dirs(current_path, keep_libs)
          :error -> :ok
        end

        prune_release_dirs(current_path, name, keep_versions)
        unregister_releases(node, registered, keep_versions)
    end

    :ok
  end

  # The current and previous versions are always kept. If releases_retention asks for more,
  # the newest other release directories by mtime are added up to that count. Only versions
  # the node has installed count: a failed upgrade leaves a directory, and can leave a .rel.
  @spec versions_to_keep(String.t(), MapSet.t(), any(), any()) :: MapSet.t()
  defp versions_to_keep(current_path, installed, from_version, to_version) do
    retention =
      case Application.get_env(:foundation, :releases_retention) do
        value when is_integer(value) -> max(value, 2)
        _ -> 2
      end

    base = [to_string(from_version), to_string(to_version)]

    extra =
      "#{current_path}/releases"
      |> release_version_dirs()
      |> Enum.filter(&(&1.version in installed and &1.version not in base))
      |> Enum.sort_by(& &1.mtime, :desc)
      |> Enum.take(retention - length(base))
      |> Enum.map(& &1.version)

    MapSet.new(base ++ extra)
  end

  @spec release_version_dirs(String.t()) :: [%{version: String.t(), mtime: integer()}]
  defp release_version_dirs(releases_dir) do
    case File.ls(releases_dir) do
      {:ok, entries} ->
        entries
        |> Enum.map(&{&1, "#{releases_dir}/#{&1}"})
        |> Enum.filter(fn {_entry, path} -> File.dir?(path) end)
        |> Enum.map(fn {entry, path} -> %{version: entry, mtime: mtime(path)} end)

      _ ->
        []
    end
  end

  @spec mtime(String.t()) :: integer()
  defp mtime(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      _ -> 0
    end
  end

  # The "<app>-<vsn>" library directories the kept releases still use, read from each kept
  # release's .rel. :error if any .rel is unreadable, so the caller leaves lib/ alone rather
  # than delete on an incomplete set.
  @spec kept_libs(String.t(), String.t(), MapSet.t()) :: {:ok, MapSet.t()} | :error
  defp kept_libs(current_path, name, keep_versions) do
    Enum.reduce_while(keep_versions, {:ok, MapSet.new()}, fn version, {:ok, acc} ->
      rel_file = "#{current_path}/releases/#{name}-#{version}.rel"

      case :file.consult(rel_file) do
        {:ok, [{:release, _name_vsn, _erts, apps}]} ->
          libs = Enum.map(apps, fn app -> "#{elem(app, 0)}-#{elem(app, 1)}" end)
          {:cont, {:ok, MapSet.union(acc, MapSet.new(libs))}}

        reason ->
          Logger.warning(
            "Skipping library prune, cannot read #{rel_file}, reason: #{inspect(reason)}"
          )

          {:halt, :error}
      end
    end)
  end

  @spec prune_lib_dirs(String.t(), MapSet.t()) :: :ok
  defp prune_lib_dirs(current_path, keep_libs) do
    lib_dir = "#{current_path}/lib"

    with {:ok, entries} <- File.ls(lib_dir) do
      Enum.each(entries, fn entry ->
        path = "#{lib_dir}/#{entry}"

        if File.dir?(path) and not MapSet.member?(keep_libs, entry) do
          path |> File.rm_rf() |> log_removal("unused library directory", path)
        end
      end)
    end

    :ok
  end

  @spec prune_release_dirs(String.t(), String.t(), MapSet.t()) :: :ok
  defp prune_release_dirs(current_path, name, keep_versions) do
    releases_dir = "#{current_path}/releases"

    with {:ok, entries} <- File.ls(releases_dir) do
      Enum.each(entries, fn entry ->
        path = "#{releases_dir}/#{entry}"

        cond do
          File.dir?(path) and not MapSet.member?(keep_versions, entry) ->
            path |> File.rm_rf() |> log_removal("old release directory", path)

          stale_rel_file?(entry, name, keep_versions) ->
            path |> File.rm() |> log_removal("old release file", path)

          true ->
            :ok
        end
      end)
    end

    :ok
  end

  # RELEASES then lists only the kept versions. set_removed/1 rewrites RELEASES and deletes no files
  @spec unregister_releases(node(), MapSet.t(), MapSet.t()) :: :ok
  defp unregister_releases(node, registered, keep_versions) do
    registered
    |> Enum.reject(&MapSet.member?(keep_versions, &1))
    |> Enum.each(fn version ->
      case Rpc.call(node, :release_handler, :set_removed, [to_charlist(version)], @rpc_timeout) do
        :ok ->
          Logger.info("Unregistered old release: #{version}")

        reason ->
          Logger.warning(
            "Could not unregister old release: #{version}, reason: #{inspect(reason)}"
          )
      end
    end)
  end

  # File.rm_rf/1 returns {:ok, removed}, File.rm/1 returns :ok
  defp log_removal({:ok, _removed}, what, path), do: log_removal(:ok, what, path)
  defp log_removal(:ok, what, path), do: Logger.info("Pruned #{what}: #{path}")

  defp log_removal(error, what, path),
    do: Logger.warning("Could not prune #{what}: #{path}, reason: #{inspect(error)}")

  # True for a <name>-<vsn>.rel whose version is not kept. Other files (RELEASES,
  # start_erl.data) never match and are left alone.
  @spec stale_rel_file?(String.t(), String.t(), MapSet.t()) :: boolean()
  defp stale_rel_file?(entry, name, keep_versions) do
    case Regex.run(~r/^#{Regex.escape(name)}-(.+)\.rel$/, entry) do
      [_, version] -> not MapSet.member?(keep_versions, version)
      _ -> false
    end
  end

  @doc """
  Resolve the configuration of the version being installed.

  Reads the build time sys.config of the new version and runs its `runtime.exs` and Config
  Providers over RPC, producing exactly the configuration the application would have had on a
  cold boot. The file is only read, never written.
  """
  @spec resolve_runtime_config(Execute.t()) :: {:ok, runtime_config()} | {:error, any()}
  def resolve_runtime_config(%Execute{
        node: node,
        language: "elixir",
        current_path: current_path,
        to_version: to_version
      }) do
    sys_config_path = "#{current_path}/releases/#{to_version}/sys.config"

    # Read the build time config, then run runtime.exs and the Config Providers on top of it
    case :file.consult(sys_config_path) do
      {:ok, [sys_config]} ->
        run_config_providers(node, sys_config)

      reason ->
        Logger.error("Error while reading #{sys_config_path}, reason: #{inspect(reason)}")

        {:error, {:unreadable_sys_config, reason}}
    end
  end

  def resolve_runtime_config(_data), do: {:ok, []}

  @doc """
  Add the config change marker to the environment of the applications the project owns.

  `release_handler:install_release/2` calls `config_change/3` on the application callback
  module of every application whose environment differs once the relup has run. A release
  that changes code but no configuration leaves the environment as it was, so the application
  is never told that it was upgraded.

  The marker is one key, `:deployex_config_change`, holding the version being installed. It is
  added to the configuration the relup hook applies (see `install_runtime_config_hook/2`), so
  the environment always differs and `config_change/3` always runs, on the new code and with
  the new configuration in place. The application receives the key in `new` on the first hot
  upgrade after a boot and in `changed` on the following ones.

  The applications that get it are the ones a `jellyfish.json` of type `project` describes for
  this version, which is every application of an umbrella. A release with none of those files
  gets the marker on the application named after it. Either way the application has to be
  loaded on the node: the atoms are taken from `application:loaded_applications/0` there, so
  none is created from a name read in a file.

  Nothing is added unless `config_change` is set on the upgrade data, which the engine does
  for a release whose `current.json` has `hot_upgrade_config_change` set to `true`.

  The marker does not outlive the next hot upgrade: `change_appl_data/3` rebuilds the
  environment without it. So a release that does not ask, installed over one that did, still
  gets `config_change/3` called once, with the key in `removed`.

  The applications that got the marker are logged, and so is a request that marked none.
  """
  @spec add_config_change_marker(Execute.t(), runtime_config()) :: runtime_config()
  def add_config_change_marker(%Execute{name: name} = data, runtime_config)
      when is_binary(name) do
    # Upgrade data built by a version without the field reads as disabled
    if Map.get(data, :config_change, false) do
      version = to_string(data.to_version)

      data
      |> project_applications()
      |> Enum.reduce(runtime_config, fn app, config ->
        marker = [{@config_change_key, version}]
        Keyword.update(config, app, marker, &Keyword.merge(&1, marker))
      end)
    else
      runtime_config
    end
  end

  def add_config_change_marker(_data, runtime_config), do: runtime_config

  @doc """
  Add a hook to the generated relup that applies the resolved configuration from inside
  `release_handler:install_release/2`.

  The configuration used to be written back into sys.config, but that only works for values
  `:file.consult/1` can read back. An anonymous function has no textual term syntax and is
  printed as `#Fun<...>`, which OTP does not report: the file stops parsing,
  `change_appl_data/3` falls back to an empty config and every application silently reverts to
  its compile time environment.

  `change_appl_data/3` rebuilds that environment before `eval_script/5` runs the relup, so an
  instruction at the head of the script executes once the environment has been reset and
  before any `suspend`, `code_change` or `resume` can observe it.

  The configuration cannot travel in the relup either, which `release_handler` also reads with
  `:file.consult/1`. It is stashed in `:persistent_term` over RPC, which survives
  `change_appl_data/3` because it is not application environment, and the relup carries only
  abstract forms, which are plain terms:

      {apply, {erl_eval, exprs, [Forms, []]}}

  evaluating `application:set_env(persistent_term:get(Key), [{persistent, true}])`. That is the
  primitive `Config.Provider` uses on a cold start through `Application.put_all_env/2`, and
  nothing is serialized on the way. No module is compiled or loaded into the target, so this
  does not depend on the OTP version the managed application was built with.
  """
  @spec install_runtime_config_hook(Execute.t(), runtime_config()) :: :ok | {:error, any()}
  def install_runtime_config_hook(_data, []), do: :ok

  def install_runtime_config_hook(
        %Execute{node: node, current_path: current_path, to_version: to_version},
        runtime_config
      ) do
    relup_path = "#{current_path}/releases/#{to_version}/relup"

    with :ok <- stash_runtime_config(node, runtime_config),
         :ok <- splice_runtime_config_hook(relup_path) do
      Logger.info("Runtime config hook added to the relup at: #{relup_path}")

      :ok
    else
      {:error, reason} ->
        # Installing without the hook would reset every application to its compile time
        # environment, so fail here and let the engine run a full deployment instead
        Logger.error(
          "Error while adding the runtime config hook to: #{relup_path}, reason: #{inspect(reason)}"
        )

        # Nothing will consume the stash now, and it holds whatever the Config Providers
        # produced, secrets included
        _ = Rpc.call(node, :persistent_term, :erase, [@runtime_config_key], @rpc_timeout)

        {:error, reason}
    end
  end

  @spec root_dir(node :: node()) :: any()
  def root_dir(node), do: Rpc.call(node, :code, :root_dir, [], @rpc_timeout)

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================

  @spec notify_make_permanent(skip :: boolean(), data :: Execute.t()) :: :ok
  defp notify_make_permanent(true, _data), do: :ok

  defp notify_make_permanent(false, %Execute{to_version: version} = data),
    do: notify_progress(data, "Making release #{version} permanent")

  @spec notify_progress(data :: Execute.t(), msg :: String.t()) :: :ok
  defp notify_progress(%Execute{sname: sname} = data, msg) do
    add_progress(data, msg, :running)

    Phoenix.PubSub.broadcast(
      Deployer.PubSub,
      @events_topic,
      {:hot_upgrade_progress, Node.self(), sname, msg}
    )
  end

  @spec notify_complete_ok(skip :: boolean(), data :: Execute.t()) :: :ok
  defp notify_complete_ok(skip \\ false, data)

  defp notify_complete_ok(true, _data), do: :ok

  defp notify_complete_ok(_skip, %Execute{} = data) do
    notify_outcome(data, :ok, "Hot upgrade applied successfully, #{versions(data)}")
  end

  @spec notify_error(data :: Execute.t(), result :: any()) :: :ok
  defp notify_error(%Execute{} = data, result) do
    notify_outcome(data, :error, "Hot upgrade #{versions(data)} failed: #{inspect(result)}")
  end

  # The versions are on the message rather than only on the payload, so every notification
  # adapter reports them without having to know about this event
  defp notify_outcome(%Execute{sname: sname} = data, status, message) do
    add_progress(data, message, if(status == :ok, do: :success, else: :error))

    Phoenix.PubSub.broadcast(
      Deployer.PubSub,
      @events_topic,
      {:hot_upgrade_complete, Node.self(), sname, status, message}
    )

    Foundation.Notifications.notify("deployment_complete", %{
      node: node(),
      sname: sname,
      status: status,
      message: message,
      from_version: to_string(data.from_version),
      to_version: to_string(data.to_version)
    })
  end

  # Charlists by the time the upgrade runs, do_execute/1 converts them
  defp versions(%Execute{from_version: from_version, to_version: to_version}) do
    "#{from_version} -> #{to_version}"
  end

  # The names come from the release and the atoms from the node, so no atom is created from
  # a file, and an application the node has not loaded, which has no environment to compare
  # and no callback to call, gets nothing
  defp project_applications(%Execute{node: node} = data) do
    names = project_application_names(data)

    case Rpc.call(node, :application, :loaded_applications, [], @rpc_timeout) do
      loaded when is_list(loaded) ->
        applications =
          for {application, _description, _vsn} <- loaded,
              Atom.to_string(application) in names,
              do: application

        log_config_change_applications(node, names, applications)

        applications

      reason ->
        Logger.warning(
          "Could not read the loaded applications of #{node}, config_change/3 is not forced " <>
            "for this upgrade, reason: #{inspect(reason)}"
        )

        []
    end
  end

  # The version record only says what the release asked for, so a request that marked nothing
  # is reported here: the release name is not an application of the node, or no jellyfish.json
  # of this version names one
  defp log_config_change_applications(node, names, []) do
    Logger.warning(
      "config_change/3 was requested but none of #{inspect(names)} is loaded on #{node}, " <>
        "it is not forced for this upgrade"
    )
  end

  defp log_config_change_applications(node, _names, applications) do
    Logger.info("config_change/3 is forced on #{node} for: #{inspect(applications)}")
  end

  # unpack_release/1 has already put the new libraries, and their jellyfish.json, under the
  # current path. Older versions are still there, so only the files for this version count
  defp project_application_names(%Execute{
         current_path: current_path,
         name: name,
         to_version: version
       }) do
    version = to_string(version)

    "#{current_path}/lib/*-*/ebin/jellyfish.json"
    |> Path.wildcard()
    |> Enum.map(&Jellyfish.decode_jellyfish_file/1)
    |> Enum.filter(&(&1.type == "project" and &1.to == version and is_binary(&1.name)))
    |> Enum.map(& &1.name)
    |> case do
      [] -> [name]
      names -> names
    end
  end

  @spec stash_runtime_config(node(), runtime_config()) :: :ok | {:error, any()}
  defp stash_runtime_config(node, runtime_config) do
    case Rpc.call(
           node,
           :persistent_term,
           :put,
           [@runtime_config_key, runtime_config],
           @rpc_timeout
         ) do
      :ok -> :ok
      reason -> {:error, {:stash_failed, reason}}
    end
  end

  @spec splice_runtime_config_hook(binary()) :: :ok | {:error, any()}
  defp splice_runtime_config_hook(relup_path) do
    instruction = {:apply, {:erl_eval, :exprs, [runtime_config_hook_forms(), []]}}

    case :file.consult(relup_path) do
      {:ok, [{to_vsn, up, down}]} ->
        patched = {to_vsn, Enum.map(up, &prepend_instruction(&1, instruction)), down}
        File.write(relup_path, :io_lib.format(~c"%% coding: utf-8~n~tp.~n", [patched]))

      reason ->
        {:error, {:unreadable_relup, reason}}
    end
  end

  # An emulator upgrade restarts the VM, which resolves the configuration again on boot, so
  # there is nothing to apply and the script must keep restart_new_emulator at its head
  defp prepend_instruction({from_vsn, descr, [:restart_new_emulator | _] = script}, _instruction),
    do: {from_vsn, descr, script}

  defp prepend_instruction({from_vsn, descr, script}, instruction),
    do: {from_vsn, descr, [instruction | script]}

  # The forms of priv/relup/runtime_config.erl, read when DeployEx is compiled.
  #
  # Forms are plain terms, so unlike the configuration they survive the relup file, and
  # erl_eval is in stdlib so nothing has to be compiled or loaded into the target node.
  @spec runtime_config_hook_forms() :: [tuple()]
  defp runtime_config_hook_forms, do: @runtime_config_hook_forms

  # Run runtime.exs and the Config Providers for the version being installed.
  #
  # They execute over RPC inside the still running old version, so a provider that assumes a
  # cold system fails here: one that starts a process the application already owns comes back
  # as {:badrpc, {:EXIT, {{:badmatch, {:error, {:already_started, pid}}}, _}}} even though it
  # works on boot. Mirror Config.Provider.run_providers/2 and require a list back, otherwise
  # the failure reason is carried forward as if it were the configuration and ends up written
  # into sys.config.
  @spec run_config_providers(node(), keyword()) :: {:ok, keyword()} | {:error, any()}
  defp run_config_providers(node, sys_config) do
    sys_config
    |> Keyword.get(:elixir)
    |> Keyword.get(:config_provider_init)
    |> Map.get(:providers)
    |> Enum.reduce_while({:ok, sys_config}, fn {mod, arg}, {:ok, config} ->
      case Rpc.call(node, mod, :load, [config, arg], @rpc_timeout) do
        new_config when is_list(new_config) ->
          {:cont, {:ok, new_config}}

        reason ->
          Logger.error("""
          Config provider #{inspect(mod)} did not return a configuration on node #{node}, got: \
          #{inspect(reason)}. Providers run inside the already running old version, so they must \
          tolerate a started system: one that starts a process the application already owns fails \
          here with {:already_started, pid} even though it works on a cold boot.\
          """)

          {:halt, {:error, {:config_provider_failed, mod, reason}}}
      end
    end)
  end

  # systools reports through format_error/1 on the module it returns, which turns a term
  # such as {file_problem, {File, {open, enoent}}} into the sentence it would have printed
  defp format_systools(node, module, term) do
    case Rpc.call(node, module, :format_error, [term], @rpc_timeout) do
      formatted when is_list(formatted) or is_binary(formatted) ->
        formatted |> IO.chardata_to_string() |> String.trim()

      _ ->
        inspect(term)
    end
  rescue
    _ -> inspect(term)
  end

  # A release can carry the jellyfish.json of an upgrade that is not this one, when it was
  # built in a directory that built others before:
  #
  #   * under the library of a previous version, which a rebar3 release packs with its own.
  #     One of the project would not match the versions of this upgrade, and turn it into
  #     a full deployment
  #   * for a dependency that moved in an earlier release and not since, which would be
  #     reported as moving in every release
  #
  # Only the libraries the new release lists count, and among those, a dependency the
  # running release does not already have at that version. A release whose .rel cannot be
  # read is checked as it always was, with every file
  defp jellyfish_files_of_upgrade(files, %Check{} = check) do
    new_libs = release_libs(check.new_path, check.name, check.to_version)
    running_libs = release_libs(check.current_path, check.name, check.from_version)

    {kept, ignored} =
      Enum.split_with(files, fn file ->
        in_release?(file, new_libs) and not already_running?(file, running_libs)
      end)

    if ignored != [] do
      Logger.info(
        "Ignoring the jellyfish.json of another upgrade: " <>
          Enum.map_join(ignored, ", ", &Path.relative_to(&1, check.new_path))
      )
    end

    kept
  end

  defp in_release?(_file, nil), do: true

  # .../lib/<app>-<vsn>/ebin/jellyfish.json
  defp in_release?(file, libs),
    do: MapSet.member?(libs, file |> Path.dirname() |> Path.dirname() |> Path.basename())

  defp already_running?(_file, nil), do: false

  defp already_running?(file, libs) do
    case Jellyfish.decode_jellyfish_file(file) do
      %{type: "dependency", name: name, to: to} when is_binary(name) and is_binary(to) ->
        MapSet.member?(libs, "#{name}-#{to}")

      _project ->
        false
    end
  rescue
    # A file that cannot be read is left to check_jellyfish_files/3
    _error -> false
  end

  # A release that says it can be hot-upgraded, and brings another runtime: a different
  # ERTS, or a new version of an application nobody wrote an appup for, as Elixir itself when
  # the release was built with a newer one. No relup can be built for it, and finding that
  # out while installing would ghost the version and leave every instance where it is. It
  # is a full deployment, and is told so here.
  #
  # An application the release adds needs no appup. A release whose .rel cannot be read is
  # not judged, and takes the path it always took
  @spec check_runtime(Check.t()) :: :ok | {:error, {:runtime_changed | :no_appup, any()}}
  defp check_runtime(%Check{} = check) do
    with %{} = new <- release_contents(check.new_path, check.name, check.to_version),
         %{} = running <- release_contents(check.current_path, check.name, check.from_version) do
      cond do
        new.erts != running.erts ->
          {:error, {:runtime_changed, "erts #{running.erts} -> #{new.erts}"}}

        (missing = applications_without_appup(check.new_path, running.apps, new.apps)) != [] ->
          {:error, {:no_appup, missing}}

        true ->
          :ok
      end
    else
      _unreadable -> :ok
    end
  end

  defp applications_without_appup(new_path, running_apps, new_apps) do
    for {app, to} <- Enum.sort(new_apps),
        from = running_apps[app],
        from not in [nil, to],
        not appup_from?("#{new_path}/lib/#{app}-#{to}/ebin/#{app}.appup", from),
        do: "#{app} #{from} -> #{to}"
  end

  # An appup names the versions it upgrades from as they are, or as a regular expression,
  # which is what the applications of OTP do
  defp appup_from?(appup, from) do
    case :file.consult(appup) do
      {:ok, [{_to, upgrade_from, _downgrade_to}]} when is_list(upgrade_from) ->
        Enum.any?(upgrade_from, fn
          {version, _script} when is_binary(version) ->
            Regex.match?(Regex.compile!(version), from)

          {version, _script} ->
            to_string(version) == from

          _other ->
            false
        end)

      _no_appup ->
        false
    end
  rescue
    _error -> false
  end

  # The "<app>-<vsn>" libraries of a release, see release_contents/3
  @spec release_libs(String.t() | nil, String.t() | nil, any()) :: MapSet.t() | nil
  defp release_libs(path, name, version) do
    case release_contents(path, name, version) do
      %{apps: apps} -> MapSet.new(apps, fn {app, app_version} -> "#{app}-#{app_version}" end)
      nil -> nil
    end
  end

  # The ERTS and the applications of a release, from its .rel. It is in the directory of the
  # version in a release as it is built, and next to it, with the version in its name,
  # once DeployEx has installed it. nil when there is none that is the one of this version
  @spec release_contents(String.t() | nil, String.t() | nil, any()) ::
          %{erts: String.t(), apps: %{String.t() => String.t()}} | nil
  defp release_contents(path, name, version) when is_binary(path) and is_binary(name) do
    version = to_string(version)

    Enum.find_value(
      [
        "#{path}/releases/#{version}/#{name}.rel",
        "#{path}/releases/#{name}-#{version}.rel",
        "#{path}/releases/#{name}.rel"
      ],
      fn rel_file ->
        with {:ok, [{:release, {_name, rel_version}, {:erts, erts}, apps}]} <-
               :file.consult(rel_file),
             true <- to_string(rel_version) == version do
          %{
            erts: to_string(erts),
            apps: Map.new(apps, fn app -> {to_string(elem(app, 0)), to_string(elem(app, 1))} end)
          }
        else
          _unreadable -> nil
        end
      end
    )
  end

  defp release_contents(_path, _name, _version), do: nil

  defp check_jellyfish_files(files, from_version, to_version) do
    response =
      Enum.reduce_while(files, [], fn file, acc ->
        appup_info = Jellyfish.decode_jellyfish_file(file)
        dir = Path.dirname(file)

        # Determine version validation strategy based on upgrade type
        # For project upgrades, use the provided versions
        # For dependency upgrades, use versions from metadata (dependencies have
        # independent versioning from the main project)
        {from, to} =
          case appup_info.type do
            "dependency" ->
              {to_charlist(appup_info.from), to_charlist(appup_info.to)}

            _ ->
              {from_version, to_version}
          end

        with true <- "#{from}" == appup_info.from,
             true <- "#{to}" == appup_info.to,
             [appup] <- Path.wildcard("#{dir}/*.appup"),
             :ok <- check_app_up(appup, from, to) do
          {:cont, acc ++ [appup_info]}
        else
          {:error, reason} ->
            {:halt, {:error, reason}}

          false ->
            {:halt, {:error, :no_match_versions}}

          _ ->
            {:halt, []}
        end
      end)

    case response do
      [] ->
        {:error, :not_found}

      {:error, reason} ->
        {:error, reason}

      jellyfish_info ->
        {:ok, jellyfish_info}
    end
  end

  # The run is written before each broadcast, so a reader that gets the event finds the step in the table
  defp start_progress(%Execute{name: name} = data) do
    put_progress(name, %Progress{
      sname: data.sname,
      from_version: to_string(data.from_version),
      to_version: to_string(data.to_version)
    })
  end

  # A message with no run started is dropped, like the first one a version receives after a hot upgrade
  # into it, since the previous version started that run
  defp add_progress(%Execute{name: name}, message, state) do
    case progress(name) do
      %Progress{messages: messages} = progress ->
        put_progress(name, %{progress | state: state, messages: messages ++ [message]})

      nil ->
        :ok
    end
  end

  defp put_progress(name, %Progress{} = progress) do
    ensure_progress_table()
    true = :ets.insert(@progress_table, {name, %{progress | updated_at: DateTime.utc_now()}})
    :ok
  end

  # A server that a hot upgrade brought to this version did not create the table in init/1
  defp ensure_progress_table do
    if :ets.whereis(@progress_table) == :undefined,
      do: :ets.new(@progress_table, [:set, :protected, :named_table])

    :ok
  end
end
