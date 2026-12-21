# Horde

[![Hex version](https://img.shields.io/hexpm/v/horde.svg)](https://hex.pm/packages/horde)
[![Hex documentation](https://img.shields.io/badge/docs-hexdocs-purple.svg)](https://hexdocs.pm/horde)
[![CI](https://github.com/elixir-horde/horde/actions/workflows/ci.yml/badge.svg)](https://github.com/elixir-horde/horde/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/elixir-horde/horde/blob/master/LICENSE)

**A distributed supervisor and process registry for Elixir applications.**

Horde helps you start, name, and find processes across a cluster of connected
Erlang nodes. It uses [DeltaCrdt](https://github.com/derekkraan/delta_crdt_ex)
to share membership and process information between replicas.

[Getting started](https://hexdocs.pm/horde/getting_started.html) |
[Cluster setup](https://hexdocs.pm/horde/libcluster.html) |
[Consistency guide](https://hexdocs.pm/horde/eventual_consistency.html) |
[API reference](https://hexdocs.pm/horde)

## What Horde provides

- **`Horde.DynamicSupervisor`** starts and supervises processes across a
  cluster. When a node leaves, eligible processes can be restarted on remaining
  nodes; their in-memory state is not transferred.
- **`Horde.Registry`** associates names with processes across the cluster and
  supports `:via` tuples for addressing them.
- **Dynamic membership** lets Horde track visible Erlang nodes automatically,
  or use membership configured by your application.

For example, two nodes can each run a registry and a supervisor. Their CRDTs
exchange metadata, while workers run on the nodes that supervise them:

```text
Node A                                      Node B
Registry          <---- CRDT sync ---->     Registry
DynamicSupervisor <---- CRDT sync ---->     DynamicSupervisor
    |                                           |
  workers                                     workers
```

Horde's APIs resemble Elixir's `DynamicSupervisor` and `Registry`, but they are
not interchangeable in every situation. In particular, distributed state is
eventually consistent: different nodes can temporarily disagree, and duplicate
processes can exist during failures or membership changes. See
[Consistency and trade-offs](#consistency-and-trade-offs) before relying on
cluster-wide uniqueness.

## Installation

Add Horde to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:horde, "~> 0.10.0"}
  ]
end
```

Then run `mix deps.get`. See [Hex](https://hex.pm/packages/horde) for available
releases and their requirements.

## Quick start

Add a registry and a dynamic supervisor to your application's supervision tree:

```elixir
defmodule MyApp.Application do
  use Application

  def start(_type, _args) do
    children = [
      {Horde.Registry, name: MyApp.Registry, keys: :unique, members: :auto},
      {Horde.DynamicSupervisor,
       name: MyApp.DistributedSupervisor, strategy: :one_for_one, members: :auto}
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: MyApp.Supervisor)
  end
end
```

Ensure your application's `application/0` configuration in `mix.exs` includes
`mod: {MyApp.Application, []}`.

Define a worker in `lib/my_app/worker.ex` that registers its name through Horde:

```elixir
defmodule MyApp.Worker do
  use GenServer

  def start_link(name) do
    case GenServer.start_link(__MODULE__, name, name: via(name)) do
      {:error, {:already_started, _pid}} -> :ignore
      result -> result
    end
  end

  def via(name), do: {:via, Horde.Registry, {MyApp.Registry, name}}

  @impl true
  def init(name), do: {:ok, name}

  @impl true
  def handle_call(:ping, _from, name), do: {:reply, {:pong, name}, name}
end
```

Start the application with `iex -S mix`, then start and address the worker:

```elixir
{:ok, _pid} = Horde.DynamicSupervisor.start_child(
  MyApp.DistributedSupervisor,
  {MyApp.Worker, "alice"}
)

{:pong, "alice"} = GenServer.call(MyApp.Worker.via("alice"), :ping)
```

The worker treats an already-registered name as `:ignore`, which is useful when
a supervised process is restarted after a naming conflict. This example works
on one node; see the next section to connect multiple nodes. Registry updates
propagate asynchronously between nodes, so remote lookups may need to be
retried.

## Connecting a cluster

Horde manages its own membership, but **does not discover or connect Erlang
nodes**. Connect nodes yourself or use a library such as
[libcluster](https://hexdocs.pm/libcluster).

Run the application on each node with a unique Erlang node name and a shared
cookie, and connect the nodes. For a local-only example, start two terminals:

```bash
iex --name node1@127.0.0.1 --cookie local_demo -S mix
iex --name node2@127.0.0.1 --cookie local_demo -S mix
```

In the first terminal, connect to the second node:

```elixir
Node.connect(:"node2@127.0.0.1")
```

Use the same registry and supervisor names on each node. With `members: :auto`,
each Horde component tracks visible connected nodes. Alternatively, configure
membership explicitly with
[`Horde.Cluster.set_members/2`](https://hexdocs.pm/horde/Horde.Cluster.html#set_members/2).
Membership and registry updates take time to propagate.

Only trusted nodes should be allowed to join the Erlang cluster. The example
cookie is for local development only; use a strong secret in production and
protect the distribution network and cookie. For configuration examples, see the
[cluster setup guide](https://hexdocs.pm/horde/libcluster.html).

## Consistency and trade-offs

Horde favors availability and eventual convergence over immediate global
consistency:

- **Names are not globally unique at every instant.** Concurrent registrations,
  partitions, and membership changes can produce conflicts. When a registry
  resolves a conflict, it sends a `:name_conflict` exit signal to the losing
  process. Design workers and their side effects for possible duplication.
- **A child spec's `:id` is not a cluster-wide uniqueness guarantee.** Use
  `Horde.Registry` to name processes, while accounting for the consistency
  limits above. `Horde.Registry` supports `keys: :unique`, not `:duplicate` or
  registry partitions.
- **A restart is not state migration.** Supervised processes may restart on
  another node after a failure, but their process state must be restored by the
  application if needed.
- **Distribution strategy matters.** `Horde.UniformDistribution` is the
  default. `Horde.UniformQuorumDistribution` adds a quorum requirement and can
  reduce availability when the cluster is partitioned. Quorum depends on the
  node's membership view; consider how `members: :auto` affects that view.
  See
  [`Horde.DistributionStrategy`](https://hexdocs.pm/horde/Horde.DistributionStrategy.html)
  and the [consistency guide](https://hexdocs.pm/horde/eventual_consistency.html)
  for details.

If you only need a single global process, also consider
[Highlander](https://hex.pm/packages/highlander) or
[HighlanderPG](https://hex.pm/packages/highlander_pg).

## Operating Horde

- Configure node discovery and monitor membership; Horde does not establish
  Erlang connections for you.
- Choose synchronization settings for your workload. Shorter sync intervals
  can improve propagation time but increase network traffic.
- In long-lived clusters, rolling deployments and autoscaling can leave old
  replica identifiers in the CRDT's synchronization history, increasing network
  traffic. The optional `:prune_dots_after` setting removes identifiers no
  longer referenced by stored values. It is disabled by default: if a
  disconnected replica returns after the configured interval, removed values
  can reappear. See the
  [causal history guide](https://github.com/elixir-horde/horde/blob/master/guides/getting_started.md#controlling-crdt-causal-history)
  before enabling it.
- Plan for graceful shutdown and state recovery. See
  [`Horde.DynamicSupervisor`](https://hexdocs.pm/horde/Horde.DynamicSupervisor.html)
  and the [state handoff guide](https://hexdocs.pm/horde/state_handoff.html).

## Learn more

- [Getting started guide](https://hexdocs.pm/horde/getting_started.html)
- [Example application](https://github.com/elixir-horde/horde/tree/master/examples/hello_world)
- [Introducing Horde](https://web.archive.org/web/20250815064919/https://moosecode.nl/blog/introducing_horde)
- [ElixirConf US 2018 talk by Daniel Azuma](https://www.youtube.com/watch?v=nLApFANtkHs)
- [Horde.Process](https://hex.pm/packages/horde_process), a library built on Horde

Help us get to 1.0 by filling out the
[project survey](https://docs.google.com/forms/d/e/1FAIpQLSd0fGMuELJIKAiaR1XlvHKjpSo024cojktXjp4ASM7MSXTYfg/viewform).
You can also find the community in the Elixir Slack `#horde` channel.

## Contributing

Bug reports, documentation improvements, tests, and pull requests are welcome.
See the [contribution guide](https://github.com/elixir-horde/horde/blob/master/CONTRIBUTING.md)
and our [security policy](https://github.com/elixir-horde/horde/blob/master/SECURITY.md).

## License

Horde is available under the [MIT License](https://github.com/elixir-horde/horde/blob/master/LICENSE).
