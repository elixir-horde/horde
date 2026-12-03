defmodule Horde.ClusterTransport.Erlang do
  @moduledoc "Cluster transport using standard Erlang distribution."

  @behaviour Horde.ClusterTransport

  @impl true
  def members(), do: Node.list()

  @impl true
  def process_status(pid) when node(pid) == node() do
    if Process.alive?(pid), do: :alive, else: :dead
  end

  def process_status(pid) do
    n = node(pid)

    if n in Node.list() do
      if :erpc.call(n, Process, :alive?, [pid]), do: :alive, else: :dead
    else
      :unknown
    end
  catch
    :error, {:erpc, _reason} -> :unknown
    :exit, {:nodedown, _node} -> :unknown
    :exit, {:noproc, _} -> :unknown
  end

  @impl true
  def process_alive?(pid), do: process_status(pid) == :alive

  @impl true
  def call(node, mod, fun, args, timeout) do
    :erpc.call(node, mod, fun, args, timeout)
  end
end
