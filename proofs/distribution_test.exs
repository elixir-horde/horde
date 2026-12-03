defmodule Horde.DistributionProofsTest do
  @moduledoc """
  Verifies the quorum strategy's behavior with an empty member list.

  The laws check that there is no quorum and that every child specification
  is rejected with `:quorum_not_met`. The cutoffs exclude functions reached
  only for a nonempty member list; a successful proof establishes that those
  functions are not called in these cases.

  These laws do not establish quorum behavior for nonempty clusters, general
  placement, or distributed execution.
  """
  use ExUnit.Case, async: true
  use Lynx.Case

  laws "quorum with no members" do
    cutoff(&Horde.UniformQuorumDistribution.active_nodes/1)
    cutoff(&Horde.UniformDistribution.choose_node/2)
    cutoff(&Enum.count/2)
    cutoff(&Enum.count/1)

    law(empty_cluster_has_no_quorum,
      expects: Horde.UniformQuorumDistribution.has_quorum?([]) == false
    )

    law(empty_cluster_rejects_child_spec(spec),
      expects: Horde.UniformQuorumDistribution.choose_node(spec, []) === {:error, :quorum_not_met}
    )
  end
end
