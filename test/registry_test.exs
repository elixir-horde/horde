defmodule RegistryTest do
  use ExUnit.Case
  doctest Horde.Registry

  defmodule TestTransport do
    @behaviour Horde.ClusterTransport

    @impl true
    def members, do: []

    @impl true
    def process_status(pid) do
      :persistent_term.get({__MODULE__, pid}, :alive)
    end

    @impl true
    def process_alive?(pid), do: process_status(pid) == :alive

    @impl true
    def call(_node, _module, _function, _args, _timeout), do: raise("not implemented")

    def put_status(pid, status), do: :persistent_term.put({__MODULE__, pid}, status)
  end

  defmodule SlowTransport do
    @behaviour Horde.ClusterTransport

    @impl true
    def members, do: []

    @impl true
    def process_status(_pid) do
      Process.sleep(100)
      :alive
    end

    @impl true
    def process_alive?(_pid), do: true

    @impl true
    def call(_node, _module, _function, _args, _timeout), do: raise("not implemented")
  end

  def processes(registry) when is_atom(registry) do
    :ets.match(:"keys_#{registry}", :"$1") |> Map.new(fn [{k, _m, v}] -> {k, v} end)
  end

  describe "`use Horde.Registry, inline_options`" do
    test "accepts inline options" do
      assert {:ok, _} = Supervisor.start_link([TestRegistry4], strategy: :one_for_one)
    end

    test "inline options override defaults of Horde.Registry.child_spec/1" do
      child_spec_defaults = TestRegistry1.child_spec([])

      assert child_spec_defaults[:type] == :supervisor
      assert child_spec_defaults[:restart] == nil

      assert %{
               id: _,
               start: _,
               restart: :transient,
               type: :worker
             } = TestRegistry4.child_spec([])
    end
  end

  describe ".start_link/1" do
    test "only keys: :unique is allowed" do
      assert_raise ArgumentError, fn ->
        Horde.Registry.start_link(
          name: :horde_not_unique,
          keys: :duplicate,
          delta_crdt_options: [sync_interval: 20]
        )
      end
    end

    test "validates lookup_timeout" do
      assert_raise ArgumentError, ~r/lookup_timeout/, fn ->
        Horde.Registry.start_link(name: :invalid_timeout, keys: :unique, lookup_timeout: 0)
      end
    end
  end

  describe "module-based Registry" do
    test "can use `init` function to dynamically fetch configuration" do
      {:ok, _} = TestRegistry1.start_link([], name: :init_test_1)
      {:ok, _} = TestRegistry2.start_link([], name: :init_test_2)
      members = Horde.Cluster.members(:init_test_1)
      assert 2 = Enum.count(members)
    end
  end

  describe ".set_members/2" do
    test "two hordes can join each other" do
      horde1 = start_registry()
      horde2 = start_registry()

      Horde.Cluster.set_members(horde1, [horde1, horde2])
      Process.sleep(50)
      members = Horde.Cluster.members(horde2)
      assert 2 = Enum.count(members)
    end

    test "three nodes can make a single registry" do
      horde1 = start_registry()
      horde2 = start_registry()
      horde3 = start_registry()

      Horde.Cluster.set_members(horde1, [horde1, horde2, horde3])
      Process.sleep(100)
      members = Horde.Cluster.members(horde2)
      assert 3 = Enum.count(members)
    end
  end

  describe ".register/3" do
    test "has unique registrations" do
      horde = start_registry()

      {:ok, pid} = Horde.Registry.register(horde, "hello", :value)
      Process.sleep(20)
      assert is_pid(pid)
      assert Horde.Registry.keys(horde, self()) == ["hello"]

      assert {:error, {:already_registered, pid}} =
               Horde.Registry.register(horde, "hello", :value)

      assert pid == self()
      assert Horde.Registry.keys(horde, self()) == ["hello"]

      {:ok, pid} = Horde.Registry.register(horde, "world", :value)
      Process.sleep(20)
      assert is_pid(pid)
      assert Horde.Registry.keys(horde, self()) |> Enum.sort() == ["hello", "world"]
    end

    test "has unique registrations across processes" do
      horde = start_registry()

      {_, task} = register_task(horde, "hello", :value)
      Process.link(Process.whereis(horde))

      assert {:error, {:already_registered, ^task}} =
               Horde.Registry.register(horde, "hello", :recent)

      Process.sleep(20)

      assert Horde.Registry.keys(horde, self()) == []
      {:links, links} = Process.info(self(), :links)
      assert Process.whereis(horde) in links
    end

    test "name conflict message is received when 2 registries join" do
      horde1 = start_registry()
      horde2 = start_registry()

      {:ok, _} = Horde.Registry.register(horde1, "hello", :value)
      Process.sleep(20)

      winner_pid =
        spawn_link(fn ->
          {:ok, _} = Horde.Registry.register(horde2, "hello", :value)
          Process.sleep(:infinity)
        end)

      Process.flag(:trap_exit, true)
      Horde.Cluster.set_members(horde1, [horde1, horde2])

      assert_receive {:EXIT, _from, {:name_conflict, {"hello", :value}, ^horde1, ^winner_pid}}

      Process.flag(:trap_exit, false)

      # only the winner process is registered
      assert %{"hello" => {winner_pid, :value}} == processes(horde1)
      assert %{"hello" => {winner_pid, :value}} == processes(horde2)
    end

    test "name conflicts in separate processes" do
      horde1 = start_registry()
      horde2 = start_registry()

      process = fn horde ->
        fn ->
          {:ok, _} = Horde.Registry.register(horde, "name", nil)
          {:ok, _} = Horde.Registry.register(horde, {:other, make_ref()}, nil)
          Process.sleep(:infinity)
        end
      end

      pid1 = spawn(process.(horde1))
      Process.sleep(10)
      _pid2 = spawn(process.(horde2))

      Horde.Cluster.set_members(horde1, [horde1, horde2])

      Process.sleep(100)

      # pid1 has lost
      refute Process.alive?(pid1)

      assert [{:other, _}, "name"] = Map.keys(processes(horde1)) |> Enum.sort()
      assert [{:other, _}, "name"] = Map.keys(processes(horde2)) |> Enum.sort()
    end

    test "via callbacks" do
      horde = start_registry()

      name = {:via, Horde.Registry, {horde, "foo"}}

      {:ok, pid} = Agent.start_link(fn -> 0 end, name: name)

      assert Agent.update(name, &(&1 + 1)) == :ok

      assert Agent.get(name, & &1) == 1

      assert {:error, _} = Agent.start(fn -> raise "oops" end)

      assert {:error, {:already_started, ^pid}} = Agent.start(fn -> 0 end, name: name)
    end

    test "uses value provided in via" do
      horde = start_registry()

      name = {:via, Horde.Registry, {horde, "foo", :value}}
      {:ok, pid} = Agent.start_link(fn -> 0 end, name: name)
      assert Horde.Registry.lookup(horde, "foo") == [{pid, :value}]
    end
  end

  describe ".keys/2" do
    test "empty list if not registered" do
      horde = start_registry()
      assert [] = Horde.Registry.keys(horde, self())
    end

    test "registered keys are returned" do
      horde = start_registry()
      horde2 = start_registry()

      Horde.Cluster.set_members(horde, [horde, horde2])

      Horde.Registry.register(horde, "foo", :value)
      Horde.Registry.register(horde2, "bar", :value)

      Process.sleep(1000)

      assert Enum.sort(["foo", "bar"]) == Enum.sort(Horde.Registry.keys(horde, self()))
    end
  end

  describe ".select/2" do
    test "empty list for empty registry" do
      horde = start_registry()
      assert Horde.Registry.select(horde, [{{:_, :_, :_}, [], [:"$_"]}]) == []
    end

    test "select all" do
      horde = start_registry()

      name = {:via, Horde.Registry, {horde, "hello"}}
      {:ok, pid} = Agent.start_link(fn -> 0 end, name: name)
      {:ok, _} = Horde.Registry.register(horde, "world", :value)
      Process.sleep(20)

      assert Horde.Registry.select(horde, [
               {{:"$1", :"$2", :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}
             ])
             |> Enum.sort() == [{"hello", pid, nil}, {"world", self(), :value}]
    end

    test "select supports full match specs" do
      horde = start_registry()

      value = {1, :atom, 1}
      {:ok, _} = Horde.Registry.register(horde, "hello", value)

      Process.sleep(20)

      assert [{"hello", self(), value}] ==
               Horde.Registry.select(horde, [
                 {{"hello", :"$2", :"$3"}, [], [{{"hello", :"$2", :"$3"}}]}
               ])

      assert [{"hello", self(), value}] ==
               Horde.Registry.select(horde, [
                 {{:"$1", self(), :"$3"}, [], [{{:"$1", self(), :"$3"}}]}
               ])

      assert [{"hello", self(), value}] ==
               Horde.Registry.select(horde, [
                 {{:"$1", :"$2", value}, [], [{{:"$1", :"$2", {value}}}]}
               ])

      assert [] ==
               Horde.Registry.select(horde, [
                 {{"world", :"$2", :"$3"}, [], [{{"world", :"$2", :"$3"}}]}
               ])

      assert [] == Horde.Registry.select(horde, [{{:"$1", :"$2", {1.0, :_, :_}}, [], [:"$_"]}])

      assert [{"hello", self(), value}] ==
               Horde.Registry.select(horde, [
                 {{:"$1", :"$2", {:"$3", :atom, :"$4"}}, [],
                  [{{:"$1", :"$2", {{:"$3", :atom, :"$4"}}}}]}
               ])

      assert [{"hello", self(), {1, :atom, 1}}] ==
               Horde.Registry.select(horde, [
                 {{:"$1", :"$2", {:"$3", :"$4", :"$3"}}, [],
                  [{{:"$1", :"$2", {{:"$3", :"$4", :"$3"}}}}]}
               ])

      value2 = %{a: "a", b: "b"}
      {:ok, _} = Horde.Registry.register(horde, "world", value2)

      Process.sleep(20)

      assert [:match] ==
               Horde.Registry.select(horde, [{{"world", self(), %{b: "b"}}, [], [:match]}])

      assert ["hello", "world"] ==
               Horde.Registry.select(horde, [{{:"$1", :_, :_}, [], [:"$1"]}]) |> Enum.sort()
    end

    test "select supports guard conditions" do
      horde = start_registry()

      value = {1, :atom, 2}
      {:ok, _} = Horde.Registry.register(horde, "hello", value)
      Process.sleep(20)

      assert [{"hello", self(), {1, :atom, 2}}] ==
               Horde.Registry.select(horde, [
                 {{:"$1", :"$2", {:"$3", :"$4", :"$5"}}, [{:>, :"$5", 1}],
                  [{{:"$1", :"$2", {{:"$3", :"$4", :"$5"}}}}]}
               ])

      assert [] ==
               Horde.Registry.select(horde, [
                 {{:_, :_, {:_, :_, :"$1"}}, [{:>, :"$1", 2}], [:"$_"]}
               ])

      assert ["hello"] ==
               Horde.Registry.select(horde, [
                 {{:"$1", :_, {:_, :"$2", :_}}, [{:is_atom, :"$2"}], [:"$1"]}
               ])
    end

    test "select allows multiple specs" do
      horde = start_registry()

      {:ok, _} = Horde.Registry.register(horde, "hello", :value)
      {:ok, _} = Horde.Registry.register(horde, "world", :value)
      Process.sleep(20)

      assert ["hello", "world"] ==
               Horde.Registry.select(horde, [
                 {{"hello", :_, :_}, [], [{:element, 1, :"$_"}]},
                 {{"world", :_, :_}, [], [{:element, 1, :"$_"}]}
               ])
               |> Enum.sort()
    end

    test "select works with clustered registries" do
      horde1 = :select_clustered_a
      horde2 = :select_clustered_b

      {:ok, _} =
        Horde.Registry.start_link(
          name: horde1,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _} =
        Horde.Registry.start_link(
          name: horde2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Cluster.set_members(horde1, [horde1, horde2])

      {:ok, _} = Horde.Registry.register(horde1, "a", :value)
      Process.sleep(200)

      assert ["a"] = Horde.Registry.select(horde1, [{{:"$1", :_, :_}, [], [:"$1"]}])
      assert ["a"] = Horde.Registry.select(horde2, [{{:"$1", :_, :_}, [], [:"$1"]}])
    end

    test "raises on incorrect shape of match spec" do
      horde = start_registry()

      assert_raise ArgumentError, fn ->
        Horde.Registry.select(horde, [{:_, [], []}])
      end
    end
  end

  describe "register via callbacks" do
    defmodule ViaStatem do
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :ready, %{}}
      def handle_event(_, _, _, data), do: {:keep_state, data}
    end

    test "register a name the 'via' way" do
      horde = start_registry()

      name = {:via, Horde.Registry, {horde, "precious"}}
      {:ok, apid} = Agent.start_link(fn -> 0 end, name: name)
      Process.sleep(10)
      assert 0 = Agent.get(name, & &1)
      assert [{apid, nil}] == Horde.Registry.lookup(horde, "precious")
    end

    test "gen_statem via name is registered before start returns" do
      horde = start_registry()

      assert [{:ok, _}, {:ok, _}, {:ok, _}, {:ok, _}, {:ok, _}] =
               Enum.map(1..5, fn key ->
                 Task.async(fn ->
                   :gen_statem.start_link(
                     {:via, Horde.Registry, {horde, key}},
                     ViaStatem,
                     [],
                     []
                   )
                 end)
               end)
               |> Task.await_many()
    end
  end

  describe ".unregister/2" do
    test "can unregister processes" do
      horde = start_registry()
      horde2 = start_registry()
      Horde.Cluster.set_members(horde, [horde, horde2])

      Horde.Registry.register(horde, :one_day_fly, "value")
      assert %{one_day_fly: _id} = processes(horde)
      Process.sleep(200)
      assert %{one_day_fly: _id} = processes(horde2)

      Horde.Registry.unregister(horde, :one_day_fly)
      assert %{} == processes(horde)
      Process.sleep(200)
      assert %{} == processes(horde2)
    end

    test "can be unregistered by a process other than the holder" do
      horde = start_registry()

      holder =
        spawn(fn ->
          Horde.Registry.register(horde, :shared_key, :value)
          Process.sleep(:infinity)
        end)

      assert [{^holder, :value}] = await_lookup(horde, :shared_key, [{holder, :value}])

      # unregister from the test process, which does not hold the name
      Horde.Registry.unregister(horde, :shared_key)

      assert [] = await_lookup(horde, :shared_key, [])
      assert Process.alive?(holder)
      Process.exit(holder, :kill)
    end
  end

  describe ".unregister_match/4" do
    test "unregisters matching processes" do
      horde = start_registry()

      Horde.Registry.register(horde, "to_unregister", "match_unregister")
      Horde.Registry.register(horde, "another_key", value: 12)
      Process.sleep(20)

      :ok =
        Horde.Registry.unregister_match(
          horde,
          "another_key",
          [value: :"$1"],
          [{:>, :"$1", 12}]
        )

      Process.sleep(20)

      assert Enum.sort(["another_key", "to_unregister"]) ==
               Enum.sort(Horde.Registry.keys(horde, self()))

      :ok =
        Horde.Registry.unregister_match(
          horde,
          "another_key",
          [value: :"$1"],
          [{:>, :"$1", 11}]
        )

      Process.sleep(20)

      assert ["to_unregister"] = Horde.Registry.keys(horde, self())

      :ok =
        Horde.Registry.unregister_match(
          horde,
          "to_unregister",
          "doesn't match"
        )

      Process.sleep(20)

      assert [{self(), "match_unregister"}] == Horde.Registry.lookup(horde, "to_unregister")

      assert ["to_unregister"] = Horde.Registry.keys(horde, self())

      :ok =
        Horde.Registry.unregister_match(
          horde,
          "to_unregister",
          "match_unregister"
        )

      Process.sleep(200)

      assert [] = Horde.Registry.lookup(horde, "to_unregister")
      assert [] = Horde.Registry.keys(horde, self())
    end
  end

  describe ".dispatch/4" do
    test "dispatches to correct processes" do
      horde = start_registry()

      Horde.Registry.register(horde, "d1", "value1")
      Horde.Registry.register(horde, "d2", "value2")
      Process.sleep(20)

      assert :ok =
               Horde.Registry.dispatch(horde, "d1", fn [{pid, value}] ->
                 send(pid, {:value, value})
               end)

      assert_received({:value, "value1"})

      defmodule TestSender do
        def send([{pid, value}]), do: Kernel.send(pid, {:value, value})
      end

      assert :ok = Horde.Registry.dispatch(horde, "d2", {TestSender, :send, []})

      assert_received({:value, "value2"})
    end
  end

  describe ".count/1" do
    test "returns correct number" do
      horde = start_registry()

      Horde.Registry.register(horde, "foo", "foo")
      Horde.Registry.register(horde, "bar", "bar")
      Process.sleep(20)
      assert 2 = Horde.Registry.count(horde)
    end
  end

  describe ".count_match/4" do
    test "returns correct number" do
      horde = start_registry()

      Horde.Registry.register(horde, "foo", "foo")
      Horde.Registry.register(horde, "bar", bar: 33)
      Process.sleep(20)

      assert 1 = Horde.Registry.count_match(horde, "foo", :_)
      assert 0 = Horde.Registry.count_match(horde, "bar", bar: 34)
      assert 1 = Horde.Registry.count_match(horde, "bar", bar: 33)

      assert 0 =
               Horde.Registry.count_match(horde, "bar", [bar: :"$1"], [
                 {:>, :"$1", 34}
               ])

      assert 1 =
               Horde.Registry.count_match(horde, "bar", [bar: :"$1"], [
                 {:>, :"$1", 32}
               ])
    end
  end

  describe ".match/4" do
    test "returns correct pids / values" do
      {:ok, _} =
        Horde.Registry.start_link(
          name: :match_horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Registry.register(:match_horde, "foo", "foo")
      Horde.Registry.register(:match_horde, "bar", bar: 33)
      Process.sleep(20)

      self = self()
      assert [{^self, "foo"}] = Horde.Registry.match(:match_horde, "foo", :_)
      assert [] = Horde.Registry.match(:match_horde, "bar", bar: 34)
      assert [{^self, bar: 33}] = Horde.Registry.match(:match_horde, "bar", bar: 33)

      assert [] =
               Horde.Registry.match(:match_horde, "bar", [bar: :"$1"], [
                 {:>, :"$1", 34}
               ])

      assert [{^self, bar: 33}] =
               Horde.Registry.match(:match_horde, "bar", [bar: :"$1"], [
                 {:>, :"$1", 32}
               ])
    end
  end

  describe ".update_value/3" do
    test "updates value" do
      {:ok, _} =
        Horde.Registry.start_link(
          name: :update_value_horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Registry.register(:update_value_horde, "foo", "foo")
      Process.sleep(20)

      assert {"bar", "foo"} =
               Horde.Registry.update_value(:update_value_horde, "foo", fn "foo" -> "bar" end)

      pid = self()

      Process.sleep(200)

      assert [{^pid, "bar"}] = Horde.Registry.lookup(:update_value_horde, "foo")
    end

    test "can only update own values" do
      {:ok, _} =
        Horde.Registry.start_link(
          name: :update_value_horde2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Task.start_link(fn ->
        Horde.Registry.register(:update_value_horde2, "foo", "bar")
        Process.sleep(200)
      end)

      Process.sleep(20)

      assert :error =
               Horde.Registry.update_value(:update_value_horde2, "foo", fn _old -> "baz" end)
    end
  end

  describe "lookup" do
    test "existing process with lookup/2" do
      horde = Horde.Registry.ClusterB

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Process.sleep(40)

      Horde.Registry.register(horde, :carmen, "foo")
      Process.sleep(20)

      assert [{self(), "foo"}] == Horde.Registry.lookup(horde, :carmen)
    end

    test "existing processes with via tuple" do
      horde = Horde.Registry.ClusterC

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Registry.register(horde, :carmen, "bar")

      Process.sleep(40)

      name = {:via, Horde.Registry, {horde, :carmen}}
      assert [{self(), "bar"}] == Horde.Registry.lookup(name)
    end
  end

  describe "sending messages" do
    test "sending message to non-existing process" do
      horde = Horde.Registry.ClusterD

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Registry.register(horde, :carmen, "carmen")
      Process.sleep(20)

      assert_raise ArgumentError, fn ->
        Horde.Registry.send({horde, :santiago}, "Where are you?")
      end
    end

    test "sending message to non-existing horde" do
      horde = Horde.Registry.ClusterE

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      spawn(fn ->
        Horde.Registry.register(horde, :carmen, "carmen")
        Process.sleep(300)
      end)

      Process.sleep(20)

      assert_raise ArgumentError, fn ->
        Horde.Registry.send({Horde.Registry.DoesNotExist, :santiago}, "Where are you?")
      end
    end

    test "sending message to existing process" do
      horde = Horde.Registry.ClusterF

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: horde,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      spawn(fn ->
        Horde.Registry.register(horde, :carmen, "carmen")
        Process.sleep(300)
      end)

      Process.sleep(20)

      assert "Where are you?" = Horde.Registry.send({horde, :carmen}, "Where are you?")
    end
  end

  describe ".meta/2, .put_meta/3 and .delete_meta/2" do
    test "can set meta in start_link/3" do
      registry = Horde.Registry.ClusterH

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: registry,
          keys: :unique,
          meta: [meta_key: :meta_value],
          delta_crdt_options: [sync_interval: 20]
        )

      assert {:ok, :meta_value} = Horde.Registry.meta(registry, :meta_key)
    end

    test "can put and get metadata" do
      registry = Horde.Registry.ClusterG

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: registry,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      :ok = Horde.Registry.put_meta(registry, :custom_key, "custom_value")

      assert {:ok, "custom_value"} = Horde.Registry.meta(registry, :custom_key)
    end

    test "meta/2 returns :error when no entry present" do
      registry = Horde.Registry.ClusterI

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: registry,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      :ok = Horde.Registry.put_meta(registry, :custom_key, "custom_value")

      assert :error = Horde.Registry.meta(registry, :non_existent)
    end

    test "meta is propagated" do
      r1 = Horde.Registry.PropagateMeta1
      r2 = Horde.Registry.PropagateMeta2

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: r1,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: r2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Cluster.set_members(r1, [r1, r2])
      Horde.Registry.put_meta(r1, :a_key, "a_value")
      Process.sleep(200)
      assert {:ok, "a_value"} = Horde.Registry.meta(r2, :a_key)
    end

    test "delete_meta is propagated" do
      r1 = Horde.Registry.PropagateMeta3
      r2 = Horde.Registry.PropagateMeta4

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: r1,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _horde} =
        Horde.Registry.start_link(
          name: r2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      Horde.Cluster.set_members(r1, [r1, r2])
      Horde.Registry.put_meta(r1, :a_key, "a_value")
      Process.sleep(200)
      assert :ok = Horde.Registry.delete_meta(r1, :a_key)
      Process.sleep(200)
      assert :error = Horde.Registry.meta(r2, :a_key)
    end
  end

  describe "failure scenarios" do
    test "a process exits and is cleaned up" do
      registry = Horde.Registry.ClusterJ

      {:ok, _} =
        Horde.Registry.start_link(
          name: registry,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      %{pid: pid} =
        Task.async(fn ->
          Horde.Registry.register(registry, "key", nil)
          Process.sleep(100)
        end)

      Process.sleep(60)
      assert [{^pid, nil}] = Horde.Registry.lookup(registry, "key")
      assert 1 = Horde.Registry.count_match(registry, "key", :_)

      Process.sleep(100)
      assert 0 = Horde.Registry.count_match(registry, "key", :_)

      assert [] = Horde.Registry.keys(registry, pid)
    end

    test "a node removed from the cluster no longer exposes its retained processes" do
      reg1 = Horde.Registry.ClusterK
      reg2 = Horde.Registry.ClusterL

      {:ok, _} =
        Horde.Registry.start_link(
          name: reg1,
          keys: :unique,
          members: [reg1, reg2],
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _} =
        Horde.Registry.start_link(
          name: reg2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      %{pid: pid} =
        Task.async(fn ->
          Horde.Registry.register(reg1, "key", nil)
          Process.sleep(400)
        end)

      Process.sleep(200)

      assert [{^pid, nil}] = Horde.Registry.lookup(reg1, "key")
      assert [{^pid, nil}] = Horde.Registry.lookup(reg2, "key")

      Horde.Cluster.set_members(reg2, [reg2])

      Process.sleep(200)

      assert [] = Horde.Registry.lookup(reg2, "key")
    end

    test "a key registered by a removed member is restored when the member rejoins" do
      reg1 = start_registry()
      reg2 = start_registry()
      self = self()

      Horde.Cluster.set_members(reg1, [reg1, reg2])
      Horde.Cluster.set_members(reg2, [reg1, reg2])
      Process.sleep(200)

      {:ok, _} = Horde.Registry.register(reg1, "key", :value)
      Process.sleep(200)
      assert [{^self, :value}] = Horde.Registry.lookup(reg2, "key")
      assert [{^self, :value}] = Horde.Registry.lookup(reg1, "key")

      Horde.Cluster.set_members(reg2, [reg2])
      Process.sleep(200)
      assert [] = Horde.Registry.lookup(reg2, "key")

      Horde.Cluster.set_members(reg1, [reg1, reg2])
      Horde.Cluster.set_members(reg2, [reg1, reg2])
      Process.sleep(200)

      assert [{^self, :value}] = Horde.Registry.lookup(reg2, "key")
    end

    test "a name is taken over by a new registry when the original member is gone" do
      reg_a = start_registry()
      reg_b = start_registry()

      Horde.Cluster.set_members(reg_a, [reg_a, reg_b])
      Horde.Cluster.set_members(reg_b, [reg_a, reg_b])
      Process.sleep(100)

      p1 = start_registered_process(reg_a, "key", :value)
      Process.sleep(100)
      assert [{^p1, :value}] = Horde.Registry.lookup(reg_b, "key")

      # A is evicted by its peer; its registration is hidden but the process lives
      Horde.Cluster.set_members(reg_b, [reg_b])
      Process.sleep(100)
      assert [] = Horde.Registry.lookup(reg_b, "key")
      assert Process.alive?(p1)

      # C registers the same name, then joins the cluster
      reg_c = start_registry()
      p2 = start_registered_process(reg_c, "key", :value)
      Process.sleep(100)
      assert [{^p2, :value}] = Horde.Registry.lookup(reg_c, "key")

      Horde.Cluster.set_members(reg_b, [reg_b, reg_c])
      Horde.Cluster.set_members(reg_c, [reg_b, reg_c])
      Process.sleep(200)

      # the conflict is resolved: the cluster agrees on C's entry, p1 is gone
      assert [{^p2, :value}] = Horde.Registry.lookup(reg_b, "key")
      refute Process.alive?(p1)
      assert Process.alive?(p2)

      # A rejoins; all registries agree on a single valid entry
      Horde.Cluster.set_members(reg_a, [reg_a, reg_b, reg_c])
      Horde.Cluster.set_members(reg_b, [reg_a, reg_b, reg_c])
      Horde.Cluster.set_members(reg_c, [reg_a, reg_b, reg_c])
      Process.sleep(300)

      assert %{"key" => {^p2, :value}} = processes(reg_a)
      assert %{"key" => {^p2, :value}} = processes(reg_b)
      assert %{"key" => {^p2, :value}} = processes(reg_c)
      refute Process.alive?(p1)
      assert Process.alive?(p2)
    end

    test "a live holder survives a stale remove update" do
      horde = start_registry()

      holder = start_registered_process(horde, "key", :value)
      Process.sleep(100)
      assert [{^holder, :value}] = Horde.Registry.lookup(horde, "key")

      # simulate a stale remove arriving from the CRDT layer while the
      # holder lives (retransmitted delete, GC purge side effect, netsplit
      # artifact): the entry must be defended, not deleted
      send(horde, {:crdt_update, [{:remove, {:key, "key"}}]})
      Process.sleep(200)

      assert [{^holder, :value}] = Horde.Registry.lookup(horde, "key")
      assert Process.alive?(holder)
      Process.exit(holder, :kill)
    end

    test "removing a member keeps a key registered again since the member held it" do
      reg1 = Horde.Registry.ClusterM
      reg2 = Horde.Registry.ClusterN

      {:ok, _} =
        Horde.Registry.start_link(
          name: reg1,
          keys: :unique,
          members: [reg1, reg2],
          delta_crdt_options: [sync_interval: 20]
        )

      {:ok, _} =
        Horde.Registry.start_link(
          name: reg2,
          keys: :unique,
          delta_crdt_options: [sync_interval: 20]
        )

      old_pid = start_registered_process(reg2, "key", nil)

      Process.sleep(200)
      assert [{^old_pid, nil}] = Horde.Registry.lookup(reg1, "key")

      new_pid = spawn(fn -> Process.sleep(:infinity) end)

      # The member is removed and the key is registered again before reg1 has
      # applied either change to its table, so the removal is applied first,
      # against a table that still lists the key under the removed member. This
      # is the order a node departure produces when a supervisor restarts the
      # departed node's processes on a survivor.
      :sys.suspend(reg1)
      DeltaCrdt.drop(:"#{reg1}.Crdt", [{:member, {reg2, node()}}], :infinity)

      DeltaCrdt.put(
        :"#{reg1}.Crdt",
        {:key, "key"},
        {{reg1, node()}, new_pid, nil},
        :infinity
      )

      :sys.resume(reg1)
      Process.sleep(200)

      assert [{^new_pid, nil}] = Horde.Registry.lookup(reg1, "key")
    end
  end

  describe "listeners" do
    test "receives :register and :unregister events" do
      Process.register(self(), :test_process)
      reg = start_registry(listeners: [:test_process], keys: :unique)

      %{pid: task_pid} =
        task =
        Task.async(fn ->
          Horde.Registry.register(reg, :task, :task_value)
          Process.sleep(200)
        end)

      Task.await(task)
      assert_receive {:register, ^reg, :task, ^task_pid, :task_value}, 200
      assert_receive {:unregister, ^reg, :task, ^task_pid}, 200
    end

    test "an unavailable incumbent does not block a live registration" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      this_node = node()

      TestTransport.put_status(existing_pid, :unknown)
      TestTransport.put_status(incoming_pid, :alive)

      send(
        registry,
        {:crdt_update, [{:add, {:key, "key"}, {{registry, this_node}, incoming_pid, :new}}]}
      )

      Process.sleep(50)

      assert [{^incoming_pid, :new}] =
               await_lookup(registry, "key", [{incoming_pid, :new}])

      assert {{^registry, ^this_node}, ^incoming_pid, :new} =
               DeltaCrdt.get(:"#{registry}.Crdt", {:key, "key"})

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "an unavailable incoming process does not replace a live incumbent" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      this_node = node()

      TestTransport.put_status(existing_pid, :alive)
      TestTransport.put_status(incoming_pid, :unknown)

      send(
        registry,
        {:crdt_update, [{:add, {:key, "key"}, {{registry, this_node}, incoming_pid, :new}}]}
      )

      _ = :sys.get_state(registry)

      assert [{^existing_pid, :old}] =
               await_lookup(registry, "key", [{existing_pid, :old}])

      assert {{^registry, ^this_node}, ^existing_pid, :old} =
               DeltaCrdt.get(:"#{registry}.Crdt", {:key, "key"})

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "an unavailable incoming process replaces an unavailable incumbent so lookup recovers" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      this_node = node()

      TestTransport.put_status(existing_pid, :unknown)
      TestTransport.put_status(incoming_pid, :unknown)

      DeltaCrdt.put(
        :"#{registry}.Crdt",
        {:key, "key"},
        {{registry, this_node}, incoming_pid, :new},
        :infinity
      )

      _ = :sys.get_state(registry)

      TestTransport.put_status(incoming_pid, :alive)

      assert [{^incoming_pid, :new}] = Horde.Registry.lookup(registry, "key")

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "an unavailable incoming process from a missing member does not replace an unavailable incumbent" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      missing_member = {:missing_registry, :other@node}

      TestTransport.put_status(existing_pid, :unknown)
      TestTransport.put_status(incoming_pid, :unknown)

      DeltaCrdt.put(
        :"#{registry}.Crdt",
        {:key, "key"},
        {missing_member, incoming_pid, :new},
        :infinity
      )

      _ = :sys.get_state(registry)

      assert_raise Horde.Registry.LookupError, fn ->
        Horde.Registry.lookup(registry, "key")
      end

      assert_raise Horde.Registry.LookupError, fn ->
        Horde.Registry.register(registry, "key", :duplicate)
      end

      TestTransport.put_status(existing_pid, :alive)

      assert [{^existing_pid, :old}] = Horde.Registry.lookup(registry, "key")

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "a deferred conflict is resolved when the incoming member appears" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      member = {:later_registry, node()}
      crdt = :"#{registry}.Crdt"

      TestTransport.put_status(existing_pid, :unknown)
      TestTransport.put_status(incoming_pid, :unknown)

      DeltaCrdt.put(crdt, {:key, "key"}, {member, incoming_pid, :new}, :infinity)
      _ = :sys.get_state(registry)

      assert_raise Horde.Registry.LookupError, fn ->
        Horde.Registry.register(registry, "key", :duplicate)
      end

      DeltaCrdt.put(crdt, {:member, member}, 1, :infinity)
      _ = :sys.get_state(registry)
      TestTransport.put_status(incoming_pid, :alive)

      assert [{^incoming_pid, :new}] = Horde.Registry.lookup(registry, "key")
      assert Process.alive?(existing_pid)

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "a deferred conflict does not overwrite a newer CRDT winner" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      deferred_pid = start_registered_process(registry, "other", :deferred)
      winner_pid = start_registered_process(registry, "third", :winner)
      member = {:later_registry, node()}
      crdt = :"#{registry}.Crdt"

      TestTransport.put_status(existing_pid, :unknown)
      TestTransport.put_status(deferred_pid, :unknown)
      DeltaCrdt.put(crdt, {:key, "key"}, {member, deferred_pid, :deferred}, :infinity)
      _ = :sys.get_state(registry)

      :sys.suspend(registry)
      TestTransport.put_status(deferred_pid, :alive)
      DeltaCrdt.put(crdt, {:member, member}, 1, :infinity)
      DeltaCrdt.put(crdt, {:key, "key"}, {{registry, node()}, winner_pid, :winner}, :infinity)
      :sys.resume(registry)
      _ = :sys.get_state(registry)

      assert [{^winner_pid, :winner}] = Horde.Registry.lookup(registry, "key")
      assert {{^registry, _}, ^winner_pid, :winner} = DeltaCrdt.get(crdt, {:key, "key"})
      assert Process.alive?(deferred_pid)

      Process.exit(existing_pid, :kill)
      Process.exit(deferred_pid, :kill)
      Process.exit(winner_pid, :kill)
    end

    test "an unavailable incoming process replaces a dead incumbent so lookup recovers" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      existing_pid = start_registered_process(registry, "key", :old)
      incoming_pid = start_registered_process(registry, "other", :new)
      this_node = node()

      TestTransport.put_status(existing_pid, :dead)
      TestTransport.put_status(incoming_pid, :unknown)

      DeltaCrdt.put(
        :"#{registry}.Crdt",
        {:key, "key"},
        {{registry, this_node}, incoming_pid, :new},
        :infinity
      )

      _ = :sys.get_state(registry)

      TestTransport.put_status(incoming_pid, :alive)

      assert [{^incoming_pid, :new}] = Horde.Registry.lookup(registry, "key")

      Process.exit(existing_pid, :kill)
      Process.exit(incoming_pid, :kill)
    end

    test "query and dispatch APIs report unavailable registrations" do
      registry = start_registry(keys: :unique, transport: TestTransport)
      pid = start_registered_process(registry, "key", :value)

      TestTransport.put_status(pid, :unknown)

      for operation <- [
            fn -> Horde.Registry.lookup(registry, "key") end,
            fn -> Horde.Registry.count(registry) end,
            fn -> Horde.Registry.keys(registry, pid) end,
            fn -> Horde.Registry.match(registry, "key", :_) end,
            fn -> Horde.Registry.count_match(registry, "key", :_) end,
            fn -> Horde.Registry.select(registry, [{{"key", :"$1", :"$2"}, [], [:"$$"]}]) end,
            fn -> Horde.Registry.dispatch(registry, "key", fn _entries -> :ok end) end
          ] do
        assert_raise Horde.Registry.LookupError, operation
      end

      Process.exit(pid, :kill)
    end

    test "lookup raises when liveness cannot be determined before the timeout" do
      registry =
        start_registry(keys: :unique, transport: SlowTransport, lookup_timeout: 10)

      {:ok, _} = Horde.Registry.register(registry, "key", :value)
      started_at = System.monotonic_time(:millisecond)

      error =
        assert_raise Horde.Registry.LookupError, fn ->
          Horde.Registry.lookup(registry, "key")
        end

      assert error.reason == :timeout
      assert System.monotonic_time(:millisecond) - started_at < 100
    end

    test "receives :register and :unregister from another node" do
      Process.register(self(), :test_process)
      reg = start_registry(listeners: [:test_process], keys: :unique)
      reg2 = start_registry(keys: :unique)
      Horde.Cluster.set_members(reg, [reg, reg2])

      %{pid: task_pid} =
        task =
        Task.async(fn ->
          Horde.Registry.register(reg2, :task, :task_value)
          Process.sleep(200)
        end)

      Task.await(task)

      assert_receive {:register, ^reg, :task, ^task_pid, :task_value}, 200
      assert_receive {:unregister, ^reg, :task, ^task_pid}, 200
    end

    test "receives :unregister and :register for conflicting processes" do
      Process.register(self(), :test_process)
      reg = start_registry(listeners: [:test_process], keys: :unique)
      reg2 = start_registry(keys: :unique)

      t1_pid = start_registered_process(reg, :task, :task_value)
      t1_ref = Process.monitor(t1_pid)
      t2_pid = start_registered_process(reg2, :task, :task_value)

      assert_receive {:register, ^reg, :task, ^t1_pid, :task_value}, 200

      Horde.Cluster.set_members(reg, [reg, reg2])

      assert_receive {:unregister, ^reg, :task, ^t1_pid}, 200
      assert_receive {:register, ^reg, :task, ^t2_pid, :task_value}, 200
      assert_receive {:DOWN, ^t1_ref, :process, ^t1_pid, {:name_conflict, _, _, _}}, 200
      assert Process.alive?(t2_pid)
    end
  end

  test "when part of a supervision tree, behaves as expected" do
    start_supervised!(ASupervisionTree)

    pid_initial = AServer.pid()

    ASupervisionTree.registry()
    |> Process.exit(:kill)

    Process.sleep(100)

    pid_final = AServer.pid()

    assert pid_initial != pid_final
  end

  defp register_task(registry, key, value) do
    parent = self()

    {:ok, task} =
      Task.start(fn ->
        send(parent, Horde.Registry.register(registry, key, value))
        Process.sleep(:infinity)
      end)

    assert_receive {:ok, owner}
    {owner, task}
  end

  defp start_registered_process(registry, key, value) do
    parent = self()

    pid =
      spawn(fn ->
        Horde.Registry.register(registry, key, value)
        send(parent, {:registered, self()})
        Process.sleep(:infinity)
      end)

    assert_receive {:registered, ^pid}
    pid
  end

  defp await_lookup(registry, key, expected, attempts \\ 100)
  defp await_lookup(_registry, _key, _expected, 0), do: :timeout

  defp await_lookup(registry, key, expected, attempts) do
    case Horde.Registry.lookup(registry, key) do
      ^expected ->
        expected

      _ ->
        Process.sleep(50)
        await_lookup(registry, key, expected, attempts - 1)
    end
  end

  defp start_registry(opts \\ [keys: :unique]) do
    horde = :"h#{-:erlang.monotonic_time()}"

    {:ok, _pid} =
      Horde.Registry.start_link([name: horde, delta_crdt_options: [sync_interval: 20]] ++ opts)

    horde
  end
end
