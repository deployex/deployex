defmodule Foundation.Catalog.Local do
  @moduledoc """
  This module handles the storage information using local files and ets tables
  for temporary data
  """

  use GenServer

  alias Foundation.Catalog
  alias Foundation.Common

  @behaviour Foundation.Catalog.Adapter

  @token_table :tokens
  @applications_table :applications_by_name
  @deployex_name "deployex"
  @deployex_sname "deployex"
  @nohost_sname "nonode"
  @config_key_file "config.term"
  @certificate_key_file "certificate.term"

  ### ==========================================================================
  ### GenServer callback functions
  ### ==========================================================================

  def start_link(_attrs) do
    GenServer.start_link(__MODULE__, [], name: __MODULE__)
  end

  @impl true
  def init(_attrs) do
    :ets.new(@token_table, [:set, :protected, :named_table])
    # :public, not :protected like @token_table, because setup_all_apps/0 (the only writer)
    # is a plain function called directly by any process, not routed through this GenServer
    :ets.new(@applications_table, [:set, :public, :named_table])

    setup_all_apps()

    # Update deployex latest version if required
    current_version = Application.spec(:foundation, :vsn) |> to_string()

    case Enum.at(versions(@deployex_name, []), 0) do
      %Catalog.Version{version: ^current_version} ->
        :ok

      _ ->
        add_version(%Catalog.Version{
          version: current_version,
          sname: @deployex_sname,
          name: @deployex_name,
          deployment: :full_deployment,
          inserted_at: NaiveDateTime.utc_now()
        })
    end

    {:ok, %{}}
  end

  @impl true
  def handle_call({:add_token, user_token}, _from, state) do
    :ets.insert(@token_table, {user_token.token, user_token})

    {:reply, :ok, state}
  end

  def handle_call({:delete_token, token}, _from, state) do
    :ets.delete(@token_table, token)

    {:reply, :ok, state}
  end

  # Each entry is a session token issued at sign-in, there is no source to rebuild it
  # from but itself. An upgrade that changes its shape also changes this module, and
  # starts writing and reading the new shape from then on
  @impl true
  def code_change(_old_vsn, state, _extra), do: {:ok, state}

  @impl true
  def add_user_session_token(user_token) do
    Common.call_gen_server(__MODULE__, {:add_token, user_token})
  end

  @impl true
  def get_user_session_token_by_token(token) do
    case :ets.lookup(@token_table, token) do
      [{_, value}] -> value
      _ -> nil
    end
  end

  @impl true
  def delete_user_session_token(token) do
    Common.call_gen_server(__MODULE__, {:delete_token, token})
  end

  ### ==========================================================================
  ### Foundation.Catalog.Adapter callback functions
  ### ==========================================================================

  @impl true
  def setup_all_apps do
    # One shared directory for the crash dumps of the monitored applications. Observer Web
    # only lists dumps from the directories it is given, so the dashboard shows them on its
    # Crashdump page without a copy out of the host
    File.mkdir_p!(crash_dump_dir())
    Application.put_env(:observer_web, :crashdump_dirs, [crash_dump_dir()])

    refresh_applications_cache()

    # Applications
    Enum.each(applications(), fn %{name: name} -> setup_new_app(name) end)
    # Deployex
    setup_new_app(@deployex_name)

    :ok
  end

  # node_info/1 is called once per instance every time a page lists several of them (the
  # Logs and Terminal pages, for one), so caching the applications by name here turns that
  # listing O(apps + instances) instead of O(apps * instances). Called from setup_all_apps/0
  # (so the cache is always built before the first node_info/1 call) and from
  # Sentinel.Config.Watcher once it applies an :applications change, the only other place
  # :foundation's :applications env changes while running
  @impl true
  def refresh_applications_cache do
    apps = applications()

    :ets.delete_all_objects(@applications_table)
    :ets.insert(@applications_table, Enum.map(apps, &{&1.name, &1}))

    :ok
  end

  @impl true
  def setup_new_app(name) do
    File.mkdir_p!(config_path(name))
    File.mkdir_p!(certificate_path(name))
    File.mkdir_p!(history_version_path(name))
    File.mkdir_p!(ghosted_version_path(name))

    # setup_new_node/1 creates it when an instance is created. An instance that is already
    # on disk is started without it, and the directory is not always there any more: the
    # logs of a container are not kept with /var/lib/deployex when only that is on a volume
    if name != @deployex_name, do: File.mkdir_p!("#{log_path()}/#{name}")

    :ok
  end

  @impl true
  def setup_new_node(sname) do
    case node_info(sname) do
      %{name: name} ->
        [new_path(sname), current_path(sname), previous_path(sname)]
        |> Enum.each(&File.mkdir_p!/1)

        File.mkdir_p!("#{log_path()}/#{name}")
        File.touch(stdout_path(sname))
        File.touch(stderr_path(sname))

        :ok

      nil ->
        :ok
    end
  end

  @impl true
  def cleanup(nil), do: :ok

  def cleanup(sname) do
    case node_info(sname) do
      %{name: name} ->
        File.rm_rf("#{service_path(name)}/#{sname}")
        :ok

      nil ->
        :ok
    end
  end

  @impl true
  def applications, do: Application.fetch_env!(:foundation, :applications)

  @impl true
  def create_sname(name) do
    suffix = Common.random_small_alphanum()
    "#{name}-#{suffix}"
  end

  @impl true
  def node_info(nil), do: nil

  def node_info(node_or_sname) when is_atom(node_or_sname) do
    node_or_sname |> Atom.to_string() |> node_info()
  end

  def node_info(node_or_sname) do
    parse_sname = fn sname, node, hostname ->
      case String.split(sname, ["-"]) do
        [name, suffix] ->
          case :ets.lookup(@applications_table, name) do
            [{^name, %{language: language}}] ->
              %Catalog.Node{
                node: node,
                sname: sname,
                name: name,
                hostname: hostname,
                suffix: suffix,
                language: language
              }

            _ ->
              nil
          end

        [name] when name in [@deployex_sname, @nohost_sname] ->
          %Catalog.Node{
            node: Node.self(),
            sname: @deployex_name,
            name: @deployex_sname,
            hostname: hostname,
            suffix: "",
            language: "elixir"
          }

        _ ->
          nil
      end
    end

    case String.split(node_or_sname, ["@"]) do
      [sname, hostname] ->
        node = String.to_atom("#{sname}@#{hostname}")
        parse_sname.(sname, node, hostname)

      [sname] ->
        hostname = Common.node_host()
        node = String.to_atom("#{sname}@#{hostname}")
        parse_sname.(sname, node, hostname)
    end
  end

  @impl true
  def stdout_path(@deployex_sname) do
    log_path = Application.fetch_env!(:foundation, :log_path)
    "#{log_path}/deployex-stdout.log"
  end

  def stdout_path(sname) do
    case node_info(sname) do
      %{name: name} ->
        log_path = Application.fetch_env!(:foundation, :monitored_app_log_path)
        "#{log_path}/#{name}/#{sname}-stdout.log"

      _ ->
        nil
    end
  end

  @impl true
  def stderr_path(@deployex_sname) do
    log_path = Application.fetch_env!(:foundation, :log_path)
    "#{log_path}/deployex-stderr.log"
  end

  def stderr_path(sname) do
    case node_info(sname) do
      %{name: name} ->
        log_path = Application.fetch_env!(:foundation, :monitored_app_log_path)
        "#{log_path}/#{name}/#{sname}-stderr.log"

      _ ->
        nil
    end
  end

  # One flat directory for the crash dumps of every monitored app, named by sname, which
  # alone already tells them apart
  @impl true
  def crash_dump_path(sname), do: "#{crash_dump_dir()}/#{sname}.dump"

  # A dump is as large as what the node held, and a full deployment starts a new sname, which
  # leaves the dump of the previous one behind: only the newest of each application stay.
  # The suffix of an sname has no dash, so "myapp" does not match the dumps of "myapp-web"
  @impl true
  def prune_crash_dumps(name, keep) do
    dir = crash_dump_dir()
    dump? = &Regex.match?(~r/^#{Regex.escape(name)}-[0-9a-z]+\.dump$/, &1)

    with {:ok, files} <- File.ls(dir) do
      files
      |> Enum.filter(dump?)
      |> Enum.map(&"#{dir}/#{&1}")
      |> Enum.sort_by(&dump_mtime/1, :desc)
      |> Enum.drop(keep)
      |> Enum.each(&File.rm/1)
    end

    :ok
  end

  # A dump removed by hand between the listing and here sorts last
  defp dump_mtime(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime
      {:error, _reason} -> 0
    end
  end

  @impl true
  def bin_path(@deployex_sname, _bin_service) do
    Application.fetch_env!(:foundation, :install_path) <> "/bin/deployex"
  end

  # credo:disable-for-lines:1
  def bin_path(sname, bin_service) do
    %{name: name, language: language} = node_info(sname)

    cond do
      bin_service == :new and language in ["elixir", "erlang"] ->
        "#{new_path(sname)}/bin/#{name}"

      bin_service == :new and language in ["gleam"] ->
        "#{new_path(sname)}/erlang-shipment"

      bin_service == :current and language in ["elixir", "erlang"] ->
        "#{current_path(sname)}/bin/#{name}"

      bin_service == :current and language in ["gleam"] ->
        "#{current_path(sname)}/erlang-shipment"

      true ->
        nil
    end
  end

  @impl true
  def service_path(name), do: "#{var_path()}/service/#{name}"

  @impl true
  def new_path(nil), do: nil

  def new_path(sname) do
    %{name: name} = node_info(sname)
    "#{service_path(name)}/#{sname}/new"
  end

  @impl true
  def current_path(nil), do: nil

  def current_path(sname) do
    %{name: name} = node_info(sname)
    "#{service_path(name)}/#{sname}/current"
  end

  @impl true
  def previous_path(nil), do: nil

  def previous_path(sname) do
    %{name: name} = node_info(sname)
    "#{service_path(name)}/#{sname}/previous"
  end

  @impl true
  def versions(name, options) do
    sname = Keyword.get(options, :sname)

    sorted_list =
      name
      |> history_version_path()
      |> list()
      |> Enum.sort_by(& &1.inserted_at, {:desc, NaiveDateTime})

    if sname do
      Enum.filter(sorted_list, &(&1.sname == sname))
    else
      sorted_list
    end
  end

  @impl true
  def add_version(%{name: name} = version) do
    name
    |> history_version_path()
    |> insert_by_timestamp(version)
  end

  # The newest relups kept per application. One is written per hot upgrade attempt, and an
  # application the size of a Phoenix project has relups of tens of kilobytes
  @relups_kept 20

  @impl true
  def add_relup(name, %{from_version: from_version, to_version: to_version} = relup) do
    # Written beside the file and then renamed, so a write that is cut short never leaves
    # half a relup under the name that is read
    with {:ok, file} <- relup_file(name, from_version, to_version),
         :ok <- File.mkdir_p(Path.dirname(file)),
         :ok <- File.write("#{file}.tmp", :erlang.term_to_binary(relup)),
         :ok <- File.rename("#{file}.tmp", file) do
      prune_relups(name)
    end
  end

  @impl true
  def relup(name, from_version, to_version) do
    with {:ok, file} <- relup_file(name, from_version, to_version),
         {:ok, data} <- File.read(file) do
      Plug.Crypto.non_executable_binary_to_term(data)
    else
      _no_relup -> nil
    end
  rescue
    # A file that is not a term, which reads as no relup rather than failing the page or the
    # request that asked for it
    ArgumentError -> nil
  end

  # The versions end up in a file name, and reach here from a request too
  defp relup_file(name, from_version, to_version) do
    if Enum.all?([name, from_version, to_version], &file_name_part?/1) do
      {:ok, "#{relup_path(name)}/#{from_version}_to_#{to_version}.relup"}
    else
      {:error, :invalid_relup_name}
    end
  end

  defp file_name_part?(value) when is_binary(value),
    do:
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._+-]*\z/, value) and
        not String.contains?(value, "..")

  defp file_name_part?(_value), do: false

  defp prune_relups(name) do
    path = relup_path(name)

    path
    |> File.ls!()
    |> Enum.map(&"#{path}/#{&1}")
    |> Enum.sort_by(&File.stat!(&1, time: :posix).mtime, :desc)
    |> Enum.drop(@relups_kept)
    |> Enum.each(&File.rm/1)

    :ok
  end

  # The newest appup/jellyfish records kept per application. One is written per hot upgrade
  # attempt, same lifetime as a relup
  @appups_kept 20

  @impl true
  def add_appup(name, %{from_version: from_version, to_version: to_version} = appup) do
    # Written beside the file and then renamed, so a write that is cut short never leaves
    # half an appup record under the name that is read
    with {:ok, file} <- appup_file(name, from_version, to_version),
         :ok <- File.mkdir_p(Path.dirname(file)),
         :ok <- File.write("#{file}.tmp", :erlang.term_to_binary(appup)),
         :ok <- File.rename("#{file}.tmp", file) do
      prune_appups(name)
    end
  end

  @impl true
  def appup(name, from_version, to_version) do
    with {:ok, file} <- appup_file(name, from_version, to_version),
         {:ok, data} <- File.read(file) do
      Plug.Crypto.non_executable_binary_to_term(data)
    else
      _no_appup -> nil
    end
  rescue
    # A file that is not a term, which reads as no appup rather than failing the page or the
    # request that asked for it
    ArgumentError -> nil
  end

  # The versions end up in a file name, and reach here from a request too
  defp appup_file(name, from_version, to_version) do
    if Enum.all?([name, from_version, to_version], &file_name_part?/1) do
      {:ok, "#{appup_path(name)}/#{from_version}_to_#{to_version}.appup"}
    else
      {:error, :invalid_appup_name}
    end
  end

  defp prune_appups(name) do
    path = appup_path(name)

    path
    |> File.ls!()
    |> Enum.map(&"#{path}/#{&1}")
    |> Enum.sort_by(&File.stat!(&1, time: :posix).mtime, :desc)
    |> Enum.drop(@appups_kept)
    |> Enum.each(&File.rm/1)

    :ok
  end

  @impl true
  def ghosted_versions(name) do
    name
    |> ghosted_version_path()
    |> list()
  end

  @impl true
  def add_ghosted_version(version_map) when is_map(version_map) do
    # Retrieve current ghosted version list
    current_list = ghosted_versions(version_map.name)

    ghosted_version? = Enum.any?(current_list, &(&1.version == version_map.version))

    # Add the version if not in the list
    if ghosted_version? == false do
      version_map.name
      |> ghosted_version_path()
      |> insert_by_timestamp(version_map)

      {:ok, [version_map | current_list]}
    else
      {:ok, current_list}
    end
  end

  @impl true
  def remove_ghosted_version(name, version) do
    path = ghosted_version_path(name)

    # Entries are stored one file per version, named by the timestamp they were ghosted at,
    # so the file holding a version is found by reading it back
    path
    |> File.ls!()
    |> Enum.each(fn file ->
      entry_path = "#{path}/#{file}"

      case read_term(entry_path) do
        %{version: ^version} -> File.rm(entry_path)
        _ -> :ok
      end
    end)

    {:ok, ghosted_versions(name)}
  end

  @impl true
  def clear_ghosted_versions(name) do
    path = ghosted_version_path(name)

    path
    |> File.ls!()
    |> Enum.each(&File.rm("#{path}/#{&1}"))

    {:ok, []}
  end

  @impl true
  def config(name) do
    name
    |> config_path()
    |> get_by_key(@config_key_file)
  end

  @impl true
  def config_update(name, config) do
    name
    |> config_path()
    |> insert_by_key(@config_key_file, config)

    {:ok, config}
  end

  @impl true
  def certificate(name) do
    name
    |> certificate_path()
    |> get_by_key(@certificate_key_file)
  end

  @impl true
  def certificate_update(name, certificate) do
    name
    |> certificate_path()
    |> insert_by_key(@certificate_key_file, certificate)

    {:ok, certificate}
  end

  ### ==========================================================================
  ### Private functions
  ### ==========================================================================
  defp var_path, do: Application.fetch_env!(:foundation, :var_path)
  defp crash_dump_dir, do: "#{var_path()}/crash_dumps"
  defp log_path, do: Application.fetch_env!(:foundation, :monitored_app_log_path)

  defp config_path(name),
    do: "#{var_path()}/storage/#{name}/deployex/config"

  defp certificate_path(name),
    do: "#{var_path()}/storage/#{name}/certificate"

  defp history_version_path(@deployex_name),
    do: "#{var_path()}/storage/#{@deployex_name}/deployex/history"

  defp history_version_path(name),
    do: "#{var_path()}/storage/#{name}/deployex/history"

  defp ghosted_version_path(name),
    do: "#{var_path()}/storage/#{name}/deployex/ghosted"

  # Created when the first relup is kept, an installation that was hot upgraded to this
  # version never ran setup_new_app/1 with it
  defp relup_path(name),
    do: "#{var_path()}/storage/#{name}/deployex/relup"

  # Created when the first appup record is kept, same as relup_path/1
  defp appup_path(name),
    do: "#{var_path()}/storage/#{name}/deployex/appup"

  defp insert_by_timestamp(path, data) do
    file = "#{System.os_time(:microsecond)}.term"
    File.write!("#{path}/#{file}", :erlang.term_to_binary(data))
  end

  defp insert_by_key(path, key, data) do
    File.write!("#{path}/#{key}", :erlang.term_to_binary(data))
  end

  defp get_by_key(path, key) do
    case File.read("#{path}/" <> key) do
      {:ok, data} ->
        Plug.Crypto.non_executable_binary_to_term(data)

      {:error, _reason} ->
        nil
    end
  end

  defp list(path) do
    path
    |> File.ls!()
    |> Enum.map(&read_term("#{path}/#{&1}"))
  end

  defp read_term(path) do
    path
    |> File.read!()
    |> Plug.Crypto.non_executable_binary_to_term()
  end
end
