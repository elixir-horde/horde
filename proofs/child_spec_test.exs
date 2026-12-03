defmodule Horde.ChildSpecProofsTest do
  @moduledoc """
  Verifies the child specifications returned by Horde's registry and supervisor.

  For any name and list of remaining options, when `:name` is first in the
  options, the returned specification uses it as the child ID and passes all
  options unchanged to `start_link`. The Lean proofs check the compiled
  implementation, not a separate specification model.

  These laws do not validate the options or prove that starting either child
  succeeds or that processes are supervised correctly.
  """
  use ExUnit.Case, async: true
  use Lynx.Case

  laws "registry child specification" do
    law(registry_preserves_name_and_options(name, rest),
      requires: is_list(rest),
      expects:
        Horde.Registry.child_spec([{:name, name} | rest]) === %{
          id: name,
          start: {Horde.Registry, :start_link, [[{:name, name} | rest]]},
          type: :supervisor
        },
      proof: ~LEAN"""
      simp [«registry_preserves_name_and_options:ensures/2», Elixir.Horde.Registry.«child_spec/1»,
        Elixir.Keyword.«get/3», Erlang.lists.«keyfind/3», Erlang.erlang.«=:=/2»,
        Erlang.erlang.«is_atom/1», Erlang.erlang.«is_list/1»]
      """
    )
  end

  laws "supervisor child specification" do
    law(supervisor_preserves_name_and_options(name, rest),
      requires: is_list(rest),
      expects:
        Horde.DynamicSupervisor.child_spec([{:name, name} | rest]) === %{
          id: name,
          start: {Horde.DynamicSupervisor, :start_link, [[{:name, name} | rest]]},
          type: :supervisor
        },
      proof: ~LEAN"""
      simp [«supervisor_preserves_name_and_options:ensures/2»,
        Elixir.Horde.DynamicSupervisor.«child_spec/1», Elixir.Keyword.«get/3»,
        Erlang.lists.«keyfind/3», Erlang.erlang.«=:=/2», Erlang.erlang.«is_atom/1»,
        Erlang.erlang.«is_list/1»]
      """
    )
  end
end
