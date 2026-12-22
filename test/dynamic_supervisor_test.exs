defmodule DynamicSupervisorTest do
  require Logger
  use ExUnit.Case

  defmodule ControlledShutdownWorker do
    use GenServer

    def start_link({parent, _id}), do: GenServer.start_link(__MODULE__, parent)

    @impl true
    def init(parent) do
      Process.flag(:trap_exit, true)
      send(parent, {:controlled_started, self()})
      {:ok, {parent, false}}
    end

    @impl true
    def handle_info(:release, {parent, _released}), do: {:noreply, {parent, true}}

    @impl true
    def terminate(_reason, {parent, released}) do
      send(parent, {:controlled_stopping, self()})

      unless released do
        receive do
          :release -> :ok
        after
          15_000 -> :ok
        end
      end
    end
  end

  defp do_setup(_context) do
    n1 = :"horde_#{:rand.uniform(100_000_000)}"
    n2 = :"horde_#{:rand.uniform(100_000_000)}"
    n3 = :"horde_#{:rand.uniform(100_000_000)}"

    {:ok, horde_1_sup_pid} =
      Horde.DynamicSupervisor.start_link(
        name: n1,
        strategy: :one_for_one,
        delta_crdt_options: [sync_interval: 20]
      )

    {:ok, _} =
      Horde.DynamicSupervisor.start_link(
        name: n2,
        strategy: :one_for_one,
        delta_crdt_options: [sync_interval: 20]
      )

    {:ok, _} =
      Horde.DynamicSupervisor.start_link(
        name: n3,
        strategy: :one_for_one,
        delta_crdt_options: [sync_interval: 20]
      )

    Horde.Cluster.set_members(n1, [n1, n2, n3])

    # give the processes a couple ms to sync up
    Process.sleep(100)

    pid = self()

    task_def = %{
      id: "proc_1",
      start:
        {Task, :start_link,
         [
           fn ->
             send(pid, {:process_started, self()})
             Process.sleep(100_000)
           end
         ]},
      type: :worker,
      shutdown: 10
    }

    [
      horde_1: n1,
      horde_2: n2,
      horde_3: n3,
      horde_1_sup_pid: horde_1_sup_pid,
      task_def: task_def
    ]
  end

  defp redistribute_child_spec(name, redist) do
    %{
      id: name,
      start: {
        Horde.DynamicSupervisor,
        :start_link,
        [
          [
            name: name,
            strategy: :one_for_one,
            process_redistribution: redist,
            delta_crdt_options: [sync_interval: 20]
          ]
        ]
      },
      restart: :transient
    }
  end

  defp generate_child_spec(how_many, type) do
    0..(how_many - 1)
    |> Enum.map(fn _ ->
      name = :"child_#{:rand.uniform(100_000_000)}"

      %{
        id: name,
        start: {RebalanceTestServer, :start_link, [{name, type, self()}]}
      }
    end)
  end

  defp redistribute_setup() do
    n1 = :horde_redistribute_1
    n2 = :horde_redistribute_2
    n3 = :horde_redistribute_3_passive
    n4 = :horde_redistribute_4_passive

    members = [{n1, Node.self()}, {n2, Node.self()}]
    members_passive = [{n3, Node.self()}, {n4, Node.self()}]

    # Spawn one supervisor and add processes to it, then spawn another and redistribute
    # the processes between the two.
    {:ok, pid_n1} = start_supervised(redistribute_child_spec(n1, :active))
    {:ok, pid_n2} = start_supervised(redistribute_child_spec(n2, :active))
    {:ok, pid_n3} = start_supervised(redistribute_child_spec(n3, :passive))
    {:ok, pid_n4} = start_supervised(redistribute_child_spec(n4, :passive))

    # Start 5 child processes with randomized names
    num_workers = 10

    child_for_n2 =
      Enum.find_value(1..100, fn _ ->
        [child] = generate_child_spec(1, :active)

        if LocalClusterHelper.expected_distribution_for([child], members, n2) != [] do
          child
        end
      end)

    assert child_for_n2, "could not find a child assigned to the new member"
    cspecs = [child_for_n2 | generate_child_spec(num_workers - 1, :active)]

    cspecs
    |> Enum.each(fn spec ->
      assert Kernel.match?({:ok, _}, Horde.DynamicSupervisor.start_child(n1, spec))
    end)

    cspecs_passive = generate_child_spec(num_workers, :passive)

    cspecs_passive
    |> Enum.each(fn spec ->
      assert Kernel.match?({:ok, _}, Horde.DynamicSupervisor.start_child(n3, spec))
    end)

    [
      active: [
        n1: n1,
        n2: n2,
        pid_n1: pid_n1,
        pid_n2: pid_n2,
        children: cspecs,
        members: members
      ],
      passive: [
        n1: n3,
        n2: n4,
        pid_n1: pid_n3,
        pid_n2: pid_n4,
        children: cspecs_passive,
        members: members_passive
      ],
      num_workers: num_workers
    ]
  end

  defp proxy_ttl_spec(name, redist, %{distribution_strategy: dist_strat, proxy_message_ttl: ttl}) do
    %{
      id: name,
      start: {
        Horde.DynamicSupervisor,
        :start_link,
        [
          [
            name: name,
            strategy: :one_for_one,
            process_redistribution: redist,
            delta_crdt_options: [sync_interval: 20],
            distribution_strategy: dist_strat,
            proxy_message_ttl: ttl
          ]
        ]
      },
      restart: :transient
    }
  end

  defp proxy_ttl_setup(context) do
    n1 = :horde_proxy_ttl_1
    n2 = :horde_proxy_ttl_2
    n3 = :horde_proxy_ttl_3

    members = [{n1, Node.self()}, {n2, Node.self()}, {n3, Node.self()}]

    # Spawn one supervisor and add processes to it, then spawn another and redistribute
    # the processes between the two.
    {:ok, _pid_n1} = start_supervised(proxy_ttl_spec(n1, :active, context))
    {:ok, _pid_n2} = start_supervised(proxy_ttl_spec(n2, :active, context))
    {:ok, _pid_n3} = start_supervised(proxy_ttl_spec(n3, :active, context))

    Horde.Cluster.set_members(n1, [n1, n2, n3])

    [
      n1: n1,
      n2: n2,
      n3: n3,
      names: [n1, n2, n3],
      members: members
    ]
  end

  setup %{describe: describe} = context do
    case describe do
      "redistribute" ->
        redistribute_setup()

      "graceful shutdown" ->
        Logger.info("Skip setup for \"#{describe}\" context")

      "proxy ttl" ->
        proxy_ttl_setup(context)

      _ ->
        do_setup(context)
    end
  end

  @tag timeout: 120_000
  test "many transient processes", context do
    test_pid = self()

    number = 1000

    Enum.each(1..number, fn x ->
      Enum.random([context.horde_1, context.horde_2, context.horde_3])
      |> Horde.DynamicSupervisor.start_child(%{
        id: x,
        restart: :transient,
        start: {Task, :start_link, [fn -> send(test_pid, x) end]}
      })
    end)

    Enum.each(1..number, fn x ->
      assert_receive ^x
    end)

    Enum.each(1..number, fn x ->
      refute_receive ^x, 10
    end)
  end

  describe "module-based DynamicSupervisor" do
    test "can use `init` function to dynamically fetch configuration" do
      {:ok, _} = TestSupervisor1.start_link([], name: :init_sup_test_1)
      {:ok, _} = TestSupervisor2.start_link([], name: :init_sup_test_2)
      members = Horde.Cluster.members(:init_sup_test_1)
      assert 2 = Enum.count(members)
    end

    test "can use `child_spec` function to override defaults from Horde.DynamicSupervisor" do
      child_spec = %{
        id: 123,
        start:
          {TestSupervisor3, :start_link,
           [
             [
               custom_id: 123,
               name: :init_sup_test_3,
               strategy: :one_for_one
             ]
           ]},
        restart: :transient,
        type: :supervisor
      }

      assert ^child_spec =
               TestSupervisor3.child_spec(
                 custom_id: 123,
                 name: :init_sup_test_3,
                 strategy: :one_for_one
               )
    end
  end

  describe ".start_child/2" do
    test "starts a process", context do
      assert {:ok, pid} = Horde.DynamicSupervisor.start_child(context.horde_1, context.task_def)

      assert_receive {:process_started, ^pid}
    end

    test "does not return error when starting same process twice", context do
      assert {:ok, pid} = Horde.DynamicSupervisor.start_child(context.horde_1, context.task_def)

      assert is_pid(pid)

      assert {:ok, other_pid} =
               Horde.DynamicSupervisor.start_child(context.horde_1, context.task_def)

      assert pid != other_pid
    end

    test "starts a process with id that doesn't implement String.Chars", context do
      task_def = %{context.task_def | id: {:proc2, "string"}}

      assert {:ok, pid} = Horde.DynamicSupervisor.start_child(context.horde_1, task_def)

      assert_receive {:process_started, ^pid}
    end

    test "failed process is restarted", context do
      Horde.DynamicSupervisor.start_child(context.horde_1, context.task_def)
      assert_receive {:process_started, pid}
      Process.exit(pid, :kill)
      assert_receive {:process_started, _pid}
    end

    test "processes are started on different nodes", context do
      pid = self()

      make_task = fn x ->
        %{
          id: "proc_1",
          start:
            {Task, :start_link,
             [
               fn ->
                 send(pid, {:process_started, x, self()})
                 Process.sleep(100_000)
               end
             ]},
          type: :worker,
          shutdown: 10
        }
      end

      Enum.each(1..10, fn x ->
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          make_task.(x)
        )
      end)

      supervisor_pids =
        Enum.map(1..10, fn x ->
          assert_receive {:process_started, ^x, task_pid}
          {:links, [supervisor_pid]} = task_pid |> Process.info(:links)
          supervisor_pid
        end)
        |> Enum.uniq()

      assert Enum.uniq(supervisor_pids) |> Enum.count() > 1
    end
  end

  describe ".which_children/1" do
    test "is empty", context do
      assert [] = Horde.DynamicSupervisor.which_children(context.horde_1)
    end

    test "collects results from all horde nodes", context do
      Horde.DynamicSupervisor.start_child(context.horde_1, %{context.task_def | id: :proc_1})
      Horde.DynamicSupervisor.start_child(context.horde_1, %{context.task_def | id: :proc_2})

      assert [{:undefined, _, _, _}, {:undefined, _, _, _}] =
               Horde.DynamicSupervisor.which_children(context.horde_1)
    end
  end

  describe ".count_children/1" do
    test "counts children", context do
      1..10
      |> Enum.each(fn x ->
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          Map.put(context.task_def, :id, :"proc_#{x}")
        )
      end)

      Process.sleep(200)

      assert %{workers: 10} = Horde.DynamicSupervisor.count_children(context.horde_1)
    end
  end

  describe ".terminate_child/2" do
    test "terminates the child", context do
      {:ok, pid} =
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          Map.put(context.task_def, :id, "kill_me")
        )

      Process.sleep(200)

      :ok = Horde.DynamicSupervisor.terminate_child(context.horde_1, pid)
    end
  end

  describe "failover" do
    test "failed horde's processes are taken over by other hordes", context do
      max = 200

      1..max
      |> Enum.each(fn x ->
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          Map.put(context.task_def, :id, :"proc_#{x}")
        )
      end)

      assert %{workers: ^max} = Horde.DynamicSupervisor.count_children(context.horde_1)

      Process.sleep(1000)

      assert %{workers: ^max} = Horde.DynamicSupervisor.count_children(context.horde_2)

      Process.unlink(context.horde_1_sup_pid)
      Process.exit(context.horde_1_sup_pid, :kill)

      %{workers: workers} = Horde.DynamicSupervisor.count_children(context.horde_2)
      assert workers <= max

      Process.sleep(2000)

      assert %{workers: ^max} = Horde.DynamicSupervisor.count_children(context.horde_2)
    end
  end

  describe ".stop/3" do
    test "stopping a node causes supervised processes to shut down", context do
      max = 200

      1..max
      |> Enum.each(fn x ->
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          Map.put(context.task_def, :id, :"proc_#{x}")
        )
      end)

      Process.sleep(1000)

      assert %{workers: ^max} = Horde.DynamicSupervisor.count_children(context.horde_1)

      :ok = Horde.DynamicSupervisor.stop(context.horde_1)

      assert Horde.DynamicSupervisor.count_children(context.horde_2).workers <= max
    end
  end

  describe "graceful shutdown" do
    test "does not hand off through a stopped ProcessesSupervisor" do
      name = :shutdown_race_stopped_supervisor
      peer = {:shutdown_race_missing_survivor, node()}

      start_supervised!(
        {Horde.DynamicSupervisor,
         name: name, strategy: :one_for_one, process_redistribution: :active},
        id: name,
        restart: :temporary
      )

      assert {:ok, _} =
               Horde.DynamicSupervisor.start_child(
                 name,
                 {Task, fn -> Process.sleep(:infinity) end}
               )

      impl = Process.whereis(name)
      root = Process.whereis(:"#{name}.Supervisor")
      processes_supervisor = Process.whereis(:"#{name}.ProcessesSupervisor")
      processes_ref = Process.monitor(processes_supervisor)
      _ = :sys.get_state(impl)
      :ok = :sys.suspend(root)

      try do
        :ok = :sys.suspend(impl)
        :sys.replace_state(impl, &%{&1 | shutting_down: true})
        Process.exit(processes_supervisor, :kill)
        assert_receive {:DOWN, ^processes_ref, :process, ^processes_supervisor, _reason}

        send(
          impl,
          {:crdt_update,
           [
             {:add, {:member, peer}, 1},
             {:add, {:member_node_info, peer},
              %Horde.DynamicSupervisor.Member{
                name: peer,
                status: :alive
              }}
           ]}
        )

        :ok = :sys.resume(impl)
        assert %{shutting_down: true} = :sys.get_state(impl)
      after
        :sys.resume(root)
      end
    end

    test "waits for a child to stop before handing it off during active redistribution" do
      owner = :shutdown_race_owner
      survivor = :shutdown_race_survivor
      members = [owner, survivor]
      parent = self()

      for name <- members do
        start_supervised!(
          {Horde.DynamicSupervisor,
           name: name,
           strategy: :one_for_one,
           process_redistribution: :active,
           delta_crdt_options: [sync_interval: 20]},
          id: name,
          restart: :temporary
        )
      end

      ds_members =
        Enum.map(members, fn name ->
          %Horde.DynamicSupervisor.Member{name: {name, node()}, status: :alive}
        end)

      spec =
        Enum.find_value(1..100, fn id ->
          spec = %{
            id: id,
            start: {ControlledShutdownWorker, :start_link, [{parent, id}]},
            shutdown: 15_000
          }

          case Horde.UniformDistribution.choose_node(spec, ds_members) do
            {:ok, %{name: {^owner, _}}} -> spec
            _ -> nil
          end
        end)

      assert spec, "could not find a child assigned to the owner"
      assert {:ok, original} = Horde.DynamicSupervisor.start_child(owner, spec)
      assert_receive {:controlled_started, ^original}
      original_ref = Process.monitor(original)

      for name <- members do
        assert :ok = Horde.Cluster.set_members(name, members)
      end

      [{child_id, _}] = :ets.tab2list(:sys.get_state(owner).processes_by_id)

      assert_eventually(fn ->
        match?(
          {{^owner, _}, _, ^original},
          DeltaCrdt.get(:"#{survivor}.Crdt", {:process, child_id})
        )
      end)

      impl = Process.whereis(owner)
      impl_ref = Process.monitor(impl)
      own_member = {owner, node()}

      # Delay the shutdown diff until the child supervisor is terminating the worker.
      :sys.replace_state(:"#{owner}.Crdt", fn state ->
        on_diffs = fn diffs ->
          if Enum.any?(diffs, fn
               {:add, {:member_node_info, ^own_member}, %{status: :shutting_down}} -> true
               _ -> false
             end) do
            send(parent, {:shutdown_diff, diffs})
          else
            Horde.DynamicSupervisorImpl.on_diffs(owner, diffs)
          end
        end

        %{state | on_diffs: on_diffs}
      end)

      stop_task = Task.async(fn -> Horde.DynamicSupervisor.stop(owner) end)
      assert_receive {:shutdown_diff, diffs}, 2_000
      assert_receive {:controlled_stopping, ^original}, 2_000
      send(impl, {:crdt_update, diffs})

      refute_receive {:DOWN, ^impl_ref, :process, ^impl, _reason}, 5_300
      refute_received {:controlled_started, _replacement}
      assert Process.alive?(original)

      send(original, :release)
      assert_receive {:DOWN, ^original_ref, :process, ^original, _reason}, 2_000
      assert_receive {:controlled_started, replacement}, 5_000
      assert replacement != original
      send(replacement, :release)
      assert :ok = Task.await(stop_task, 5_000)
    end

    test "does not start a relinquished child while shutting down" do
      name = :shutdown_race_late_child
      parent = self()

      start_supervised!(
        {Horde.DynamicSupervisor, name: name, strategy: :one_for_one},
        id: name,
        restart: :temporary
      )

      impl = Process.whereis(name)
      assert :ok = GenServer.call(impl, :horde_shutting_down)

      member = {name, node()}
      info = %Horde.DynamicSupervisor.Member{name: member, status: :alive}

      spec = %{
        id: :late,
        start:
          {Task, :start_link,
           [
             fn ->
               send(parent, :late_child_started)
               Process.sleep(:infinity)
             end
           ]}
      }

      send(
        impl,
        {:crdt_update,
         [{:add, {:member_node_info, member}, info}, {:add, {:process, :late}, {nil, spec}}]}
      )

      _ = :sys.get_state(impl)

      refute_receive :late_child_started, 100
    end

    test "stopping a node moves processes over when they are ready" do
      # NOTE: here I had to disable redistribution on node :up, otherwise 
      # sometimes horde would kill the :fast process for redistribution when 
      # :horde_2_graceful is marked as :alive

      {:ok, _} =
        Horde.DynamicSupervisor.start_link(
          name: :horde_1_graceful,
          strategy: :one_for_one,
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _} =
        Horde.DynamicSupervisor.start_link(
          name: :horde_2_graceful,
          strategy: :one_for_one,
          delta_crdt_options: [sync_interval: 20]
        )

      defmodule TerminationDelay do
        use GenServer

        def init({timeout, pid}) do
          Process.flag(:trap_exit, true)
          send(pid, {:starting, timeout})
          {:ok, {timeout, pid}}
        end

        def terminate(_reason, {timeout, pid}) do
          send(pid, {:stopping, timeout})
          Process.sleep(timeout)
        end
      end

      pid = self()

      Horde.DynamicSupervisor.start_child(:horde_1_graceful, %{
        id: :fast,
        start: {GenServer, :start_link, [TerminationDelay, {500, pid}]},
        shutdown: 2000
      })

      Horde.DynamicSupervisor.start_child(:horde_1_graceful, %{
        id: :slow,
        start: {GenServer, :start_link, [TerminationDelay, {5000, pid}]},
        shutdown: 10000
      })

      Horde.Cluster.set_members(:horde_1_graceful, [:horde_1_graceful, :horde_2_graceful])

      Process.sleep(500)

      assert_receive {:starting, 500}, 200
      assert_receive {:starting, 5000}, 200

      Task.start_link(fn ->
        Horde.DynamicSupervisor.stop(:horde_1_graceful)
      end)

      assert_receive {:stopping, 500}, 100
      assert_receive {:stopping, 5000}, 100

      Process.sleep(2000)

      assert_receive {:starting, 500}, 100
      refute_receive {:starting, 5000}, 100

      Process.sleep(5000)
      assert_receive {:starting, 5000}, 100

      # we have 2 supervised processes
      processes = :sys.get_state(:horde_2_graceful).processes_by_id
      assert Horde.TableUtils.size_of(processes) == 2

      # peek into the remaining supervisor, getting the supervised pids
      pids =
        :sys.get_state(:horde_2_graceful).processes_by_id
        |> :ets.tab2list()
        |> Enum.map(&(elem(&1, 1) |> elem(2)))

      assert Enum.all?(pids, &Process.alive?/1)
    end
  end

  describe "temporary and transient processes" do
    test "temporary task gets removed from supervisor after exit" do
      test_function = fn -> Process.exit(self(), :kill) end

      child_spec = Task.child_spec(test_function)

      {:ok, _} =
        Horde.DynamicSupervisor.start_link(
          name: :horde_transient,
          strategy: :one_for_one,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.DynamicSupervisor.start_child(:horde_transient, child_spec)

      Process.sleep(50)

      assert Horde.TableUtils.size_of(:sys.get_state(:horde_transient).processes_by_id) == 0
    end

    test "transient process get removed from supervisor after exit" do
      test_function = fn -> Process.exit(self(), :normal) end

      child_spec = %{Task.child_spec(test_function) | restart: :transient}

      {:ok, _} =
        Horde.DynamicSupervisor.start_link(
          name: :horde_transient,
          strategy: :one_for_one,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.DynamicSupervisor.start_child(:horde_transient, child_spec)

      Process.sleep(200)

      assert Horde.TableUtils.size_of(:sys.get_state(:horde_transient).processes_by_id) == 0
    end

    test "transient process does not get removed from supervisor after failed exit" do
      test_function = fn -> Process.exit(self(), :error) end

      child_spec = %{Task.child_spec(test_function) | restart: :transient}

      {:ok, _} =
        Horde.DynamicSupervisor.start_link(
          name: :horde_transient,
          strategy: :one_for_one,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.DynamicSupervisor.start_child(:horde_transient, child_spec)

      processes = :sys.get_state(:horde_transient).processes_by_id
      assert Horde.TableUtils.size_of(processes) == 1
    end
  end

  describe "stress test" do
    test "registering a lot of workers doesn't cause an exit", context do
      max = 2000

      1..max
      |> Enum.each(fn x ->
        Horde.DynamicSupervisor.start_child(
          context.horde_1,
          Map.put(context.task_def, :id, :"proc_#{x}")
        )
      end)

      assert %{workers: ^max} = Horde.DynamicSupervisor.count_children(context.horde_1)
    end
  end

  defmodule IgnoringGenServer do
    use GenServer

    def start_link() do
      GenServer.start_link(__MODULE__, [])
    end

    def init(_) do
      :ignore
    end
  end

  test "can handle :ignore", context do
    spec = %{
      id: :test,
      start: {IgnoringGenServer, :start_link, []}
    }

    assert :ignore = Horde.DynamicSupervisor.start_child(context.horde_1, spec)
  end

  test "wait_for_quorum/2" do
    {:ok, _} =
      Horde.DynamicSupervisor.start_link(
        name: :horde_quorum_1,
        strategy: :one_for_one,
        distribution_strategy: Horde.UniformQuorumDistribution,
        members: [:horde_quorum_1, :horde_quorum_2, :horde_quorum_3],
        delta_crdt_options: [sync_interval: 20]
      )

    catch_exit(Horde.DynamicSupervisor.wait_for_quorum(:horde_quorum_1, 100))

    {:ok, _} =
      Horde.DynamicSupervisor.start_link(
        name: :horde_quorum_2,
        strategy: :one_for_one,
        distribution_strategy: Horde.UniformQuorumDistribution,
        members: [:horde_quorum_1, :horde_quorum_2, :horde_quorum_3],
        delta_crdt_options: [sync_interval: 20]
      )

    assert :ok == Horde.DynamicSupervisor.wait_for_quorum(:horde_quorum_1, 1000)
    assert :ok == Horde.DynamicSupervisor.wait_for_quorum(:horde_quorum_2, 1000)
  end

  defmodule LocalQuorumOfTwo do
    @behaviour Horde.DistributionStrategy

    @moduledoc """
    Places every process on the node that starts it, and needs two alive members for quorum
    """

    def choose_node(_child_spec, members) do
      {:ok, Enum.find(members, fn %{name: {name, _node}} -> Process.whereis(name) == self() end)}
    end

    def has_quorum?(members), do: Enum.count(members, &match?(%{status: :alive}, &1)) >= 2
  end

  test "losing quorum stops the local processes" do
    name = :"horde_#{:rand.uniform(100_000_000)}"

    start_supervised!(
      {Horde.DynamicSupervisor,
       name: name,
       strategy: :one_for_one,
       distribution_strategy: LocalQuorumOfTwo,
       members: [name]}
    )

    {:ok, pid} =
      Horde.DynamicSupervisor.start_child(name, {Task, fn -> Process.sleep(:infinity) end})

    ref = Process.monitor(pid)

    send(Process.whereis(name), {:set_members, [name]})

    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
  end

  test "losing quorum doesn't crash when ProcessesSupervisor is already gone" do
    name = :"horde_#{:rand.uniform(100_000_000)}"
    other = :"horde_#{:rand.uniform(100_000_000)}"
    members = [name, other]

    start_supervised!(
      {Horde.DynamicSupervisor,
       name: name,
       strategy: :one_for_one,
       distribution_strategy: LocalQuorumOfTwo,
       members: members}
    )

    start_supervised!(
      {Horde.DynamicSupervisor,
       name: other,
       strategy: :one_for_one,
       distribution_strategy: LocalQuorumOfTwo,
       members: members},
      id: other
    )

    assert :ok = Horde.DynamicSupervisor.wait_for_quorum(name, 5_000)

    {:ok, _} =
      Horde.DynamicSupervisor.start_child(name, {Task, fn -> Process.sleep(:infinity) end})

    impl = Process.whereis(name)
    ref = Process.monitor(impl)

    # Hold the root supervisor still, as if it was in the middle of shutting the tree down
    # after ProcessesSupervisor exited, while the impl handles a quorum change.
    root = Process.whereis(:"#{name}.Supervisor")
    :sys.suspend(root)
    Process.exit(Process.whereis(:"#{name}.ProcessesSupervisor"), :kill)

    send(impl, {:set_members, [name]})
    _ = :sys.get_state(impl)

    refute_receive {:DOWN, ^ref, _, _, _}, 200
    :sys.resume(root)
  end

  test "ignores stray trapped exits" do
    name = :"horde_#{:rand.uniform(100_000_000)}"
    start_supervised!({Horde.DynamicSupervisor, name: name, strategy: :one_for_one})

    impl = Process.whereis(name)
    ref = Process.monitor(impl)

    send(impl, {:EXIT, self(), :boom})

    refute_receive {:DOWN, ^ref, _, _, _}, 100
  end

  describe "redistribute" do
    test "processes should redistribute to new member nodes as they are added", context do
      n2_cspecs =
        LocalClusterHelper.expected_distribution_for(
          context.active[:children],
          context.active[:members],
          context.active[:n2]
        )

      Horde.Cluster.set_members(context.active[:n1], [context.active[:n1], context.active[:n2]])
      assert_receive {:shutdown, :active, {:shutdown, :process_redistribution}}, 5_000
      refute_receive {:shutdown, :active, :shutdown}, 100

      assert_eventually(fn ->
        LocalClusterHelper.supervisor_has_children?(context.active[:n2], n2_cspecs)
      end)
    end

    test "processes should not redistribute to new member if redistribution config is set to :passive",
         context do
      Horde.Cluster.set_members(context.passive[:n1], [context.passive[:n1], context.passive[:n2]])

      Process.sleep(500)

      assert Kernel.match?([], LocalClusterHelper.running_children(context.passive[:n2]))
    end

    test "should only redistribute on member :down but not on :alive if config is set to :passive",
         context do
      Horde.Cluster.set_members(context.passive[:n1], [context.passive[:n1], context.passive[:n2]])

      Process.sleep(500)

      # verify nothing redistributed on :alive
      assert Kernel.match?([], LocalClusterHelper.running_children(context.passive[:n2]))

      Process.unlink(context.passive[:pid_n1])
      Horde.DynamicSupervisor.stop(context.passive[:n1])

      Process.sleep(500)

      # n4 should now be running all of the children
      assert LocalClusterHelper.supervisor_has_children?(
               context.passive[:n2],
               context.passive[:children]
             )
    end
  end

  defp assert_eventually(condition, attempts \\ 100)
  defp assert_eventually(condition, 0), do: assert(condition.())

  defp assert_eventually(condition, attempts) do
    unless condition.() do
      Process.sleep(50)
      assert_eventually(condition, attempts - 1)
    end
  end

  defp wait_until_cluster_synced(names) do
    Stream.iterate(false, fn _ ->
      Process.sleep(100)

      1 ==
        names
        |> Enum.map(&Horde.Cluster.members(&1))
        |> Enum.uniq()
        |> length
    end)
    |> Enum.find(&(&1 == true))
  end

  defmodule HotPotatoDistribution do
    @behaviour Horde.DistributionStrategy

    @moduledoc """
    Distributes processes to any alive node except itself
    """

    def choose_node(_child_spec, members) do
      members
      |> Enum.filter(&match?(%{status: :alive}, &1))
      |> Enum.find(fn %{name: {name, _node}} -> Process.whereis(name) != self() end)
      |> case do
        nil ->
          {:error, :no_other_nodes_alive}

        member ->
          {:ok, member}
      end
    end

    def has_quorum?(_members), do: true
  end

  defp async_simple_task(name) do
    exunit = self()
    task_spec = Task.child_spec(fn -> send(exunit, "child alive") end)

    Task.async(fn ->
      Horde.DynamicSupervisor.start_child(name, task_spec)
    end)
  end

  describe "proxy ttl" do
    @tag proxy_message_ttl: :infinity
    @tag distribution_strategy: HotPotatoDistribution
    test "message will proxy forever if nodes disagree on member", context do
      wait_until_cluster_synced(context.names)

      assert %Task{} = task = async_simple_task(context.n1)

      refute_receive "child alive", 200
      assert nil == Task.shutdown(task)
    end

    @tag proxy_message_ttl: 10
    @tag distribution_strategy: HotPotatoDistribution
    test "start_child will add child on any node when proxy TTL expires", context do
      wait_until_cluster_synced(context.names)

      assert {:ok, {:ok, _pid}} = Task.yield(async_simple_task(context.n1))
      assert_receive "child alive", 200
    end

    @tag proxy_message_ttl: 1
    @tag distribution_strategy: Horde.UniformDistribution
    test "message will be picked up if nodes agree on member", context do
      wait_until_cluster_synced(context.names)

      assert {:ok, {:ok, _pid}} = Task.yield(async_simple_task(context.n1))
      assert_receive "child alive", 200
    end

    @tag proxy_message_ttl: 1
    @tag distribution_strategy: Horde.UniformRandomDistribution
    test "random distribution start_child with TTL of 1 will not bounce around", context do
      wait_until_cluster_synced(context.names)

      process_count = 200

      result_count =
        Enum.map(1..process_count, fn _ -> async_simple_task(context.n1) end)
        |> Task.yield_many(1_000)
        |> Enum.frequencies_by(fn {_task, {:ok, outcome}} -> elem(outcome, 0) end)

      Enum.each(1..process_count, fn _n ->
        assert_receive "child alive", 200
      end)

      assert %{ok: process_count} == result_count
    end
  end

  test "when part of a supervision tree, behaves as expected" do
    start_supervised!(ASupervisionTree)

    pid_initial = AServer.pid()

    ASupervisionTree.supervisor()
    |> Process.exit(:kill)

    Process.sleep(100)

    pid_final = AServer.pid()

    assert pid_initial != pid_final
  end
end
