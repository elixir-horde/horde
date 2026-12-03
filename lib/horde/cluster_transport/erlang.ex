defmodule Horde.ClusterTransport.Erlang do
  @moduledoc "Cluster transport using standard Erlang distribution."

  @behaviour Horde.ClusterTransport

  @impl true
  def members(), do: Node.list()

  @impl true
  def process_status(pid) when node(pid) == node() do
    if Process.alive?(pid), do: :alive, else: :dead
  end

  def process_status(pid), do: process_status(pid, 5_000)

  @impl true
  def process_status(pid, _timeout) when node(pid) == node() do
    if Process.alive?(pid), do: :alive, else: :dead
  end

  def process_status(pid, timeout) do
    n = node(pid)

    if n in Node.list() do
      if :erpc.call(n, Process, :alive?, [pid], timeout), do: :alive, else: :dead
    else
      {:unknown, :noconnection}
    end
  catch
    :error, {:erpc, reason} -> {:unknown, reason}
    :exit, reason -> {:unknown, reason}
  end

  @impl true
  def process_alive?(pid), do: process_status(pid) == :alive

  @impl true
  def call(node, mod, fun, args, timeout) do
    :erpc.call(node, mod, fun, args, timeout)
  end
end
