defmodule ScaleHelper do
  use GenServer

  def child_spec(key) do
    %{id: key, start: {__MODULE__, :start_link, [key]}}
  end

  def start_link(key), do: GenServer.start_link(__MODULE__, key)

  @impl true
  def init(key), do: {:ok, key}

  def start_child(key), do: Horde.DynamicSupervisor.start_child(TestSup, {__MODULE__, key})

  def register(key) do
    {:ok, pid} = Worker.start_link(key)
    Process.unlink(pid)
    {:ok, pid}
  end

  def diagnostics do
    names = [TestSup, TestReg, TestSup.Crdt, TestReg.Crdt, TestSup.ProcessesSupervisor]

    %{
      node: node(),
      schedulers: :erlang.system_info(:schedulers_online),
      dirty_cpu_schedulers: :erlang.system_info(:dirty_cpu_schedulers_online),
      dirty_io_schedulers: :erlang.system_info(:dirty_io_schedulers),
      run_queue: :erlang.statistics(:run_queue),
      memory: :erlang.memory(:total),
      processes:
        Map.new(names, fn name ->
          info =
            case Process.whereis(name) do
              nil ->
                :not_running

              pid ->
                Process.info(pid, [
                  :status,
                  :message_queue_len,
                  :reductions,
                  :memory,
                  :current_stacktrace
                ])
            end

          {name, info}
        end)
    }
  end

  def recovery_snapshot do
    {:ok, snapshot([])}
  catch
    :exit, {:timeout, {GenServer, :call, _args}} = reason ->
      {:retry, %{timeout: reason, diagnostics: diagnostics()}}

    :exit, {:timeout, {:sys, :get_state, _args}} = reason ->
      {:retry, %{timeout: reason, diagnostics: diagnostics()}}
  end

  def snapshot(keys) do
    supervisor = :sys.get_state(TestSup)

    children =
      supervisor.processes_by_id
      |> Horde.TableUtils.all_items_values()
      |> Enum.group_by(
        fn {_member, %{start: {__MODULE__, :start_link, [key]}}, _pid} -> key end,
        fn {_member, _spec, pid} -> pid end
      )

    %{
      registry_members: MapSet.new(Horde.Cluster.members(TestReg)),
      supervisor_members: MapSet.new(Horde.Cluster.members(TestSup)),
      alive_supervisors:
        supervisor.members_info
        |> Enum.filter(fn {_member, info} -> info.status == :alive end)
        |> MapSet.new(fn {member, _info} -> member end),
      entries: Map.new(keys, &{&1, lookup(&1)}),
      children: children
    }
  end

  defp lookup(key) do
    Horde.Registry.lookup(TestReg, key)
  rescue
    error in Horde.Registry.LookupError ->
      if error.reason == :noconnection do
        {:unavailable, :noconnection}
      else
        reraise error, __STACKTRACE__
      end
  end
end
