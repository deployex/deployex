defmodule Deployer.HotUpgrade.AppupTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Deployer.HotUpgrade.Appup
  alias Deployer.HotUpgrade.Execute
  alias Foundation.Catalog
  alias Foundation.Fixture.Catalog, as: FixtureCatalog

  # What DeployEx puts at the head of the script, see install_runtime_config_hook/2
  @runtime_config_hook {:apply, {:erl_eval, :exprs, [[{:atom, 0, :ok}], []]}}

  @up_script [
    @runtime_config_hook,
    {:load_object_code, {:myelixir, ~c"0.2.0", [MyElixir.Worker, MyElixir.Web]}},
    {:load_object_code, {:finch, ~c"0.25.0", [Finch.Pool]}},
    :point_of_no_return,
    {:load, {MyElixir.Worker, :brutal_purge, :brutal_purge}},
    {:load, {MyElixir.Web, :brutal_purge, :brutal_purge}}
  ]

  setup do
    FixtureCatalog.cleanup()

    name = "myelixir"
    sname = Catalog.create_sname(name)
    Catalog.setup_new_node(sname)
    current_path = Catalog.current_path(sname)

    data = %Execute{
      name: name,
      sname: sname,
      current_path: current_path,
      from_version: ~c"0.1.0",
      to_version: ~c"0.2.0"
    }

    %{
      name: name,
      data: data,
      current_path: current_path,
      relup_path: "#{current_path}/releases/0.2.0/relup"
    }
  end

  defp write_relup!(path, relup) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :io_lib.format(~c"%% coding: utf-8~n~tp.~n", [relup]))
  end

  defp write_app!(current_path, app, vsn, jellyfish) do
    ebin = "#{current_path}/lib/#{app}-#{vsn}/ebin"
    File.mkdir_p!(ebin)
    File.write!("#{ebin}/#{app}.appup", "{\"#{vsn}\",[{\"0.1.0\",[]}],[]}.\n")

    if jellyfish do
      File.write!("#{ebin}/jellyfish.json", Jason.encode!(jellyfish))
    end
  end

  test "save/1 keeps the appup and jellyfish.json of every application the relup loads", %{
    name: name,
    data: data,
    current_path: current_path,
    relup_path: relup_path
  } do
    write_relup!(
      relup_path,
      {~c"0.2.0", [{~c"0.1.0", [], @up_script}], []}
    )

    write_app!(current_path, "myelixir", "0.2.0", %{
      "name" => "myelixir",
      "type" => "project",
      "from" => "0.1.0",
      "to" => "0.2.0"
    })

    write_app!(current_path, "finch", "0.25.0", %{
      "name" => "finch",
      "type" => "dependency",
      "from" => "0.24.0",
      "to" => "0.25.0"
    })

    assert :ok = Appup.save(data)

    assert %{from_version: "0.1.0", to_version: "0.2.0", apps: apps} =
             Catalog.appup(name, "0.1.0", "0.2.0")

    assert Enum.sort_by(apps, & &1.app) == [
             %{
               app: "finch",
               vsn: "0.25.0",
               appup: "{\"0.25.0\",[{\"0.1.0\",[]}],[]}.\n",
               jellyfish: %{
                 name: "finch",
                 type: "dependency",
                 from: "0.24.0",
                 to: "0.25.0",
                 raw:
                   Jason.encode!(%{
                     "name" => "finch",
                     "type" => "dependency",
                     "from" => "0.24.0",
                     "to" => "0.25.0"
                   })
               }
             },
             %{
               app: "myelixir",
               vsn: "0.2.0",
               appup: "{\"0.2.0\",[{\"0.1.0\",[]}],[]}.\n",
               jellyfish: %{
                 name: "myelixir",
                 type: "project",
                 from: "0.1.0",
                 to: "0.2.0",
                 raw:
                   Jason.encode!(%{
                     "name" => "myelixir",
                     "type" => "project",
                     "from" => "0.1.0",
                     "to" => "0.2.0"
                   })
               }
             }
           ]
  end

  test "save/1 skips an application whose appup or jellyfish.json cannot be read", %{
    name: name,
    data: data,
    current_path: current_path,
    relup_path: relup_path
  } do
    write_relup!(
      relup_path,
      {~c"0.2.0", [{~c"0.1.0", [], @up_script}], []}
    )

    write_app!(current_path, "myelixir", "0.2.0", %{
      "name" => "myelixir",
      "type" => "project",
      "from" => "0.1.0",
      "to" => "0.2.0"
    })

    # finch has no jellyfish.json next to its appup
    write_app!(current_path, "finch", "0.25.0", nil)

    assert capture_log(fn -> assert :ok = Appup.save(data) end) =~
             "Could not keep the appup of finch 0.25.0"

    assert %{apps: [%{app: "myelixir"}]} = Catalog.appup(name, "0.1.0", "0.2.0")
  end

  test "save/1 never fails the upgrade", %{
    name: name,
    data: data,
    current_path: current_path,
    relup_path: relup_path
  } do
    # No relup on disk
    assert capture_log(fn -> assert :ok = Appup.save(data) end) =~
             "Could not keep the appups of myelixir 0.1.0 -> 0.2.0"

    # A relup that does not upgrade from the version the node runs
    write_relup!(relup_path, {~c"0.2.0", [{~c"0.0.9", [], []}], []})

    assert capture_log(fn -> assert :ok = Appup.save(data) end) =~ "no_script_from"

    # A version that cannot name a file, with an application whose code it loads so there is
    # something to keep and the name is actually tried
    write_app!(current_path, "myelixir", "0.2.0", %{
      "name" => "myelixir",
      "type" => "project",
      "from" => "../0.1.0",
      "to" => "0.2.0"
    })

    write_app!(current_path, "finch", "0.25.0", %{
      "name" => "finch",
      "type" => "dependency",
      "from" => "0.24.0",
      "to" => "0.25.0"
    })

    write_relup!(relup_path, {~c"0.2.0", [{~c"../0.1.0", [], @up_script}], []})

    assert capture_log(fn ->
             assert :ok = Appup.save(%{data | from_version: ~c"../0.1.0"})
           end) =~ "invalid_appup_name"

    assert Catalog.appup(name, "0.1.0", "0.2.0") == nil

    # A relup that touches no application code, only DeployEx's own hooks
    write_relup!(relup_path, {~c"0.2.0", [{~c"0.1.0", [], [@runtime_config_hook]}], []})

    assert :ok = Appup.save(data)
    assert Catalog.appup(name, "0.1.0", "0.2.0") == nil

    # Upgrade data without the application or its path has nothing to read
    assert :ok = Appup.save(%Execute{})
  end
end
