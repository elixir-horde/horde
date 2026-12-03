defmodule Horde.RegistryStatusProofsTest do
  @moduledoc """
  Verifies the registry's liveness status normalization with Lynx and Lean.

  Laws describe the result of the actual normalization function for known
  statuses, arbitrary unknown reasons, and all other terms. They also show that
  normalizing twice has the same result as normalizing once.

  These laws do not verify transport calls, timeouts, process liveness, or
  registry lookups. Lynx translates each law and reachable BEAM function to
  Lean; the `~LEAN` proof is checked against the translated law.
  """
  use ExUnit.Case, async: true
  use Lynx.Case

  laws "liveness status" do
    law(normalization_is_idempotent(status),
      expects:
        Horde.Registry.normalize_process_status(Horde.Registry.normalize_process_status(status)) ===
          Horde.Registry.normalize_process_status(status),
      proof: ~LEAN"""
      simp [«normalization_is_idempotent:ensures/1»]
      unfold Elixir.Horde.Registry.«normalize_process_status/1»
      split <;> simp [Erlang.erlang.«=:=/2»]
      """
    )

    law(unknown_reason_is_preserved(reason),
      expects: Horde.Registry.normalize_process_status({:unknown, reason}) === {:unknown, reason},
      proof: ~LEAN"""
      simp [«unknown_reason_is_preserved:ensures/1»,
        Elixir.Horde.Registry.«normalize_process_status/1», Erlang.erlang.«=:=/2»]
      """
    )

    law(invalid_status_is_unknown(status),
      requires:
        status not in [true, false, :alive, :dead, :unknown] and
          not match?({:unknown, _}, status),
      expects:
        Horde.Registry.normalize_process_status(status) ===
          {:unknown, {:invalid_status, status}},
      proof: ~LEAN"""
      simp [«invalid_status_is_unknown:requires/1»] at requires
      simp [«invalid_status_is_unknown:ensures/1»]
      unfold Elixir.Horde.Registry.«normalize_process_status/1»
      split <;> simp_all [Erlang.erlang.«=:=/2»]
      """
    )

    law(known_statuses,
      expects:
        Horde.Registry.normalize_process_status(true) == :alive and
          Horde.Registry.normalize_process_status(:alive) == :alive and
          Horde.Registry.normalize_process_status(false) == :dead and
          Horde.Registry.normalize_process_status(:dead) == :dead and
          Horde.Registry.normalize_process_status(:unknown) == {:unknown, :unknown}
    )
  end
end
