defmodule ScaleTest do
  use ExUnit.Case, async: false

  @moduletag :scale
  @moduletag timeout: :timer.minutes(20)
  @convergence_timeout :timer.minutes(3)

  test "membership, registry and child recovery converge across distributed nodes" do
    count = node_count()

    {cluster, nodes} =
      timed("start #{count} nodes", fn ->
        cluster =
          start_supervised!(
            {LocalCluster,
             {1, [applications: [:horde], environment: [test_app: [sync_interval: 200]]]}},
            id: :scale_cluster
          )

        for batch <- batches(count - 1, 3) do
          {:ok, _} = LocalCluster.start(cluster, batch)
        end

        {:ok, nodes} = LocalCluster.nodes(cluster)
        assert length(nodes) == count
        assert length(Enum.uniq(nodes)) == count
        {cluster, nodes}
      end)

    diagnostics_path = System.get_env("HORDE_SCALE_DIAGNOSTICS", "scale-diagnostics.log")

    start_supervised!(
      {Task, fn -> sample_diagnostics(nodes, diagnostics_path) end},
      id: :scale_diagnostics
    )

    timed("configure membership", fn ->
      for name <- [TestReg, TestSup] do
        members = Enum.map(nodes, &{name, &1})
        assert :ok = :erpc.call(hd(nodes), Horde.Cluster, :set_members, [name, members])
      end
    end)

    timed("converge membership", fn ->
      await_snapshots(nodes, %{}, %{})
    end)

    registry_entries =
      timed("register a process on each node", fn ->
        for {node, index} <- Enum.with_index(nodes), into: %{} do
          key = "scale-registry-#{index}"

          assert {:ok, pid} =
                   timed("register #{key} on #{node}", fn ->
                     :erpc.call(node, ScaleHelper, :register, [key])
                   end)

          assert node(pid) == node
          {key, [{pid, nil}]}
        end
      end)

    timed("converge registry and membership", fn ->
      await_snapshots(nodes, registry_entries, %{})
    end)

    children =
      timed("start distributed children", fn ->
        for {node, index} <- Enum.with_index(nodes), into: %{} do
          key = "scale-child-#{index}"

          assert {:ok, pid} =
                   timed("start #{key} through #{node}", fn ->
                     :erpc.call(node, ScaleHelper, :start_child, [key])
                   end)

          {key, pid}
        end
      end)

    timed("converge child state", fn ->
      await_snapshots(nodes, registry_entries, children)
    end)

    failed_node = children |> Map.values() |> hd() |> node()
    failed_children = Map.filter(children, fn {_key, pid} -> node(pid) == failed_node end)
    assert map_size(failed_children) > 0
    survivors = List.delete(nodes, failed_node)

    timed("stop one node and recover its children", fn ->
      assert :ok = LocalCluster.stop(cluster, failed_node)

      registry_members = Enum.map(survivors, &{TestReg, &1})

      assert :ok =
               :erpc.call(hd(survivors), Horde.Cluster, :set_members, [TestReg, registry_members])

      recovered =
        eventually("recover children on surviving nodes", fn ->
          case :erpc.call(hd(survivors), ScaleHelper, :recovery_snapshot, []) do
            {:ok, %{children: child_pids}} ->
              pids =
                Map.new(child_pids, fn
                  {key, [pid]} when is_pid(pid) -> {key, pid}
                  {key, _} -> {key, nil}
                end)

              if MapSet.new(Map.keys(pids)) == MapSet.new(Map.keys(children)) and
                   Enum.all?(pids, fn {key, pid} ->
                     is_pid(pid) and node(pid) in survivors and
                       (not Map.has_key?(failed_children, key) or pid != children[key])
                   end) do
                {:ok, pids}
              else
                {:retry, pids}
              end

            {:retry, detail} ->
              IO.puts("[scale] recovery query timed out: #{inspect(detail, limit: :infinity)}")
              {:retry, detail}
          end
        end)

      supervisor_members = Enum.map(survivors, &{TestSup, &1})

      assert :ok =
               :erpc.call(hd(survivors), Horde.Cluster, :set_members, [
                 TestSup,
                 supervisor_members
               ])

      remaining_registry =
        Map.new(registry_entries, fn {key, [{pid, nil}] = entries} ->
          {key, if(node(pid) == failed_node, do: [], else: entries)}
        end)

      await_snapshots(survivors, remaining_registry, recovered)

      actual_children =
        :erpc.call(hd(survivors), Horde.DynamicSupervisor, :which_children, [TestSup])

      actual_pids = Enum.map(actual_children, fn {_, pid, _, _} -> pid end)
      assert length(actual_pids) == count
      assert MapSet.new(actual_pids) == MapSet.new(Map.values(recovered))

      for pid <- Map.values(recovered) do
        assert :erpc.call(node(pid), Process, :alive?, [pid])
      end
    end)
  end

  defp await_snapshots(nodes, entries, children) do
    expected_reg = MapSet.new(nodes, &{TestReg, &1})
    expected_sup = MapSet.new(nodes, &{TestSup, &1})
    keys = Map.keys(entries)

    eventually("converge on #{length(nodes)} nodes", fn ->
      {snapshots, bad_nodes} = :rpc.multicall(nodes, ScaleHelper, :snapshot, [keys], 30_000)

      matching =
        Enum.count(snapshots, fn snapshot ->
          snapshot == %{
            registry_members: expected_reg,
            supervisor_members: expected_sup,
            alive_supervisors: expected_sup,
            entries: entries,
            children: Map.new(children, fn {key, pid} -> {key, [pid]} end)
          }
        end)

      if bad_nodes == [] and matching == length(nodes) do
        {:ok, :converged}
      else
        errors = Enum.filter(snapshots, &match?({:badrpc, _}, &1)) |> Enum.take(3)

        {:retry,
         %{matching: matching, expected: length(nodes), bad_nodes: bad_nodes, errors: errors}}
      end
    end)
  end

  defp eventually(description, fun) do
    deadline = System.monotonic_time(:millisecond) + @convergence_timeout
    do_eventually(description, fun, deadline)
  end

  defp do_eventually(description, fun, deadline) do
    case fun.() do
      {:ok, result} ->
        result

      {:retry, detail} ->
        if System.monotonic_time(:millisecond) >= deadline do
          flunk("Timed out waiting to #{description}: #{inspect(detail)}")
        end

        Process.sleep(1_000)
        do_eventually(description, fun, deadline)
    end
  end

  defp timed(label, fun) do
    {microseconds, result} = :timer.tc(fun)
    IO.puts("[scale] #{label}: #{Float.round(microseconds / 1_000_000, 2)}s")
    result
  end

  defp sample_diagnostics(nodes, path) do
    {samples, bad_nodes} = :rpc.multicall(nodes, ScaleHelper, :diagnostics, [], 5_000)

    entry = %{
      timestamp: DateTime.utc_now(),
      samples: samples,
      bad_nodes: bad_nodes
    }

    File.write!(path, inspect(entry, limit: :infinity, printable_limit: :infinity) <> "\n", [
      :append
    ])

    Process.sleep(10_000)
    sample_diagnostics(nodes, path)
  end

  defp node_count do
    value = System.get_env("HORDE_SCALE_NODES", "101")

    case Integer.parse(value) do
      {count, ""} when count in 2..101 -> count
      _ -> raise "HORDE_SCALE_NODES must be an integer between 2 and 101, got: #{inspect(value)}"
    end
  end

  defp batches(0, _size), do: []
  defp batches(count, size), do: [min(count, size) | batches(max(count - size, 0), size)]
end
