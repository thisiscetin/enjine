# frozen_string_literal: true

require_relative "kicker"

module Enjine
  module Mechanics
    module Abilities
      # Bargain (CR 702.166a-c): "As an additional cost to cast this spell, you may sacrifice an artifact, enchantment,
      # or token." It is announced like kicker (the `choose_kicker` decision) without making the spell kicked, then the
      # permanent is chosen (`choose_cost`) and sacrificed as the spell becomes cast (CR 601.2h). A spell is bargained
      # if that cost was paid (CR 702.166b): `{"cast_with": "bargain"}` holds then, for the abilities that say what
      # happens if it was bargained (CR 702.166c).
      class Bargain < SpellCost
        primitive :ability, :bargain,
                  description: "Bargain: as you cast this spell you may sacrifice an artifact, enchantment or token " \
                               "(announced with the `choose_kicker` decision, the permanent chosen with `choose_cost`; " \
                               "the spell isn't kicked). `{\"cast_with\": \"bargain\"}` holds if it was bargained.",
                  rules: %w[702.166a 702.166b 702.166c 601.2b 601.2h 701.21a],
                  example: "bargain"

        COST = [{ "sacrifice_permanent" => { "filter" => { "one_of" => [
          { "permanent" => { "any_of" => %w[artifact enchantment] } }, { "permanent" => { "token" => true } }
        ] } } }].freeze

        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, [], errors, path)
          new(super({ "cost" => COST }, errors, path).costs)
        end

        def initialize(costs)
          super(costs, optional: true)
        end

        def kind = :kicker
        def to_s = "Bargain"
      end
    end
  end
end
