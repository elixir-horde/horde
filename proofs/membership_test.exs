defmodule Horde.MembershipProofsTest do
  @moduledoc """
  Verifies how the dynamic supervisor detects membership changes in CRDT diffs.

  The laws check that all four membership and member-status additions and
  removals are detected. A detected change remains detected when any diff is
  prepended, while adding or removing a process does not turn an unchanged
  suffix into a membership change.

  Detection triggers the implementation's quorum and handoff handling. These
  laws check the real detection function, not CRDT delivery, quorum decisions,
  process handoff, or distributed convergence. In each law, `requires` is the
  assumption and `expects` is checked for every input satisfying it.
  """
  use ExUnit.Case, async: true
  use Lynx.Case

  laws "membership change detection" do
    law(empty_batch_has_no_membership_change,
      expects: Horde.DynamicSupervisorImpl.has_membership_changed?([]) === false
    )

    law(membership_events_are_detected(member, value, rest),
      expects:
        Horde.DynamicSupervisorImpl.has_membership_changed?([
          {:add, {:member, member}, value} | rest
        ]) and
          Horde.DynamicSupervisorImpl.has_membership_changed?([
            {:remove, {:member, member}} | rest
          ]) and
          Horde.DynamicSupervisorImpl.has_membership_changed?([
            {:add, {:member_node_info, member}, value} | rest
          ]) and
          Horde.DynamicSupervisorImpl.has_membership_changed?([
            {:remove, {:member_node_info, member}} | rest
          ])
    )

    law(preceding_diff_does_not_hide_changes(diff, suffix),
      requires: Horde.DynamicSupervisorImpl.has_membership_changed?(suffix),
      expects: Horde.DynamicSupervisorImpl.has_membership_changed?([diff | suffix]),
      proof: ~LEAN"""
      simp [«preceding_diff_does_not_hide_changes:requires/2»] at requires
      simp [«preceding_diff_does_not_hide_changes:ensures/2»]
      unfold Elixir.Horde.DynamicSupervisorImpl.«has_membership_changed?/1»
      split <;> simp_all
      """
    )

    law(process_changes_do_not_create_membership_changes(child_id, value, suffix),
      requires: Horde.DynamicSupervisorImpl.has_membership_changed?(suffix) === false,
      expects:
        Horde.DynamicSupervisorImpl.has_membership_changed?([
          {:add, {:process, child_id}, value} | suffix
        ]) === false and
          Horde.DynamicSupervisorImpl.has_membership_changed?([
            {:remove, {:process, child_id}} | suffix
          ]) === false,
      proof: ~LEAN"""
      cases h : Elixir.Horde.DynamicSupervisorImpl.«has_membership_changed?/1» suffix <;>
        simp_all [«process_changes_do_not_create_membership_changes:requires/3»,
          «process_changes_do_not_create_membership_changes:ensures/3»,
          Elixir.Horde.DynamicSupervisorImpl.«has_membership_changed?/1»,
          Erlang.erlang.«=:=/2»]
      """
    )
  end
end
