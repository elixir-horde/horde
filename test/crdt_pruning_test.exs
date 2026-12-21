defmodule CrdtPruningTest do
  use ExUnit.Case

  setup do
    previous = Application.fetch_env(:delta_crdt, :prune_dots_after)
    Application.delete_env(:delta_crdt, :prune_dots_after)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:delta_crdt, :prune_dots_after, value)
        :error -> Application.delete_env(:delta_crdt, :prune_dots_after)
      end
    end)

    :ok
  end

  test "uses the DeltaCrdt default and respects global and per-instance options" do
    for {module, name, options} <- instances() do
      assert start_crdt(module, name, options, []).prune_dots_after == :infinity
    end

    Application.put_env(:delta_crdt, :prune_dots_after, 60_000)

    for {module, name, options} <- instances() do
      assert start_crdt(module, :"#{name}Global", options, []).prune_dots_after == 60_000

      assert start_crdt(module, :"#{name}Override", options, prune_dots_after: 120_000).prune_dots_after ==
               120_000

      assert start_crdt(module, :"#{name}Disabled", options, prune_dots_after: :infinity).prune_dots_after ==
               :infinity

      assert start_crdt(module, :"#{name}Duplicate", options,
               prune_dots_after: 90_000,
               prune_dots_after: 120_000
             ).prune_dots_after == 90_000
    end
  end

  test "prunes an unreferenced replica's history through both Horde components" do
    for {module, name, options} <- instances() do
      crdt_options = [sync_interval: 20, prune_dots_after: 100]
      start_crdt(module, name, options, crdt_options)
      crdt = :"#{name}.Crdt"
      {:ok, peer} = DeltaCrdt.start_link(DeltaCrdt.AWLWWMap, sync_interval: 20)
      peer_id = :sys.get_state(peer).node_id
      key = {:registry, :pruning_test}

      DeltaCrdt.set_neighbours(peer, [crdt])
      DeltaCrdt.put(peer, key, :value)
      assert_eventually(fn -> DeltaCrdt.get(crdt, key) == :value end)
      assert Map.has_key?(:sys.get_state(crdt).crdt_state.dots, peer_id)

      GenServer.stop(peer)
      DeltaCrdt.delete(crdt, key)
      assert_eventually(fn -> not Map.has_key?(:sys.get_state(crdt).crdt_state.dots, peer_id) end)
      assert DeltaCrdt.get(crdt, key) == nil
    end
  end

  defp instances do
    [
      {Horde.Registry, :PruningRegistry, [keys: :unique]},
      {Horde.DynamicSupervisor, :PruningSupervisor, [strategy: :one_for_one]}
    ]
  end

  defp start_crdt(module, name, options, crdt_options) do
    options = [name: name, delta_crdt_options: crdt_options] ++ options
    start_supervised!(Supervisor.child_spec({module, options}, id: name))
    :sys.get_state(:"#{name}.Crdt")
  end

  defp assert_eventually(condition, attempts \\ 200)
  defp assert_eventually(condition, 0), do: assert(condition.())

  defp assert_eventually(condition, attempts) do
    unless condition.() do
      Process.sleep(10)
      assert_eventually(condition, attempts - 1)
    end
  end
end
