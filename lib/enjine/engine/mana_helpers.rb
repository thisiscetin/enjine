# frozen_string_literal: true

module Enjine
  class Engine
    # Mana abilities whose cost taps another permanent the player chooses: "{T}, Tap an untapped creature you
    # control: Add one mana of any color" (Springleaf Drum, Gene Pollinator; CR 605.3a, 602.2b, 601.2h).
    # A mana ability is paid for and resolves at once (CR 605.3a), so the permanent to tap (the "helper") is
    # part of the activation option: `tap: id`, one option per helper (times each mana choice). Tapping a
    # permanent for a cost isn't {T}, so a creature that came under its controller's control this turn may be
    # tapped (CR 302.6). With {T} in the same cost, the source can't also be its own helper: once tapped for {T}
    # it is no longer untapped (CR 601.2h, 107.5). Tapping a helper can be rewound with its source (CR 734.1).
    module ManaHelpers
      # The helper cost of a mana ability ({"tap_permanents": ...} with count 1), or nil.
      def self.helper_cost(costs) = costs.find { it.is_a?(Mechanics::Costs::TapPermanents) }

      # The untapped permanents that could be tapped for the helper cost of the mana ability `ability` of the
      # permanent `obj` (with its costs as bound, `costs`): those that aren't mana sources first, so the plain
      # answer is listed first.
      def mana_helpers(obj, costs)
        cost = ManaHelpers.helper_cost(costs) or return []
        ids = cost.candidates(self, obj)
        ids -= [obj.id] if costs.any?(Mechanics::Costs::Tap) # CR 601.2h: {T} taps the source itself
        ids.partition { chars(it).mana_abilities.empty? }.flatten
      end

      # Whether the mana ability has a helper to tap now (part of ManaAbility#activatable?).
      def mana_helper?(obj, costs) = ManaHelpers.helper_cost(costs).nil? || !mana_helpers(obj, costs).empty?

      # One activation option per helper for a mana ability with a helper cost; `options` unchanged otherwise.
      def with_mana_helpers(options, id, ref, ability)
        costs = mana_ability_costs(ref, ability)
        return options unless ManaHelpers.helper_cost(costs)

        helpers = mana_helpers(object(id), costs)
        options.flat_map { |option| helpers.map { option.merge(tap: it) } }
      end

      # Before any cost is paid: a mana ability with a helper cost needs `helper` (an option's `tap`) to be one it
      # could tap now, and one without names none.
      def check_mana_helper!(obj, costs, helper)
        return if ManaHelpers.helper_cost(costs) ? mana_helpers(obj, costs).include?(helper) : helper.nil?

        raise ArgumentError, "#{obj.id}: #{helper.inspect} can't be tapped for this mana ability's cost (tap:)"
      end

      # Affordability (ManaSources#source_units) of the mana abilities with a helper cost, `deferred` as [id, ref,
      # ability]. Each helper is tapped at most once and each source activated once:
      # - a helper that makes no mana of its own: the source adds one unit;
      # - another such source not yet used: it is tapped as the helper (it adds nothing itself), the source adds one;
      # - a mana source already counted (`by_source`): tapping it for the cost only changes which mana its unit can be,
      #   so its unit widens to the source's mana and no unit is added.
      # Greedy, in battlefield order: an estimate for which casts to offer, as convoke's is.
      def add_mana_helper_units!(index, by_source, deferred, excluded)
        sources = all_mana_sources(index).map(&:first)
        used = []
        deferred.each do |id, ref, ability|
          next if used.include?(id)

          helpers = mana_helpers(object(id), mana_ability_costs(ref, ability)) - excluded - used
          outcomes = ability.outcomes(self, object(id))
          free = helpers.find { !sources.include?(it) } || helpers.find { |h| deferred.any? { it.first == h } }
          if free
            used.push(id, free)
            by_source[id].concat(outcomes)
          elsif (counted = helpers.find { by_source.key?(it) })
            used.push(id, counted)
            by_source[counted].concat(outcomes)
          end
        end
      end
    end

    include ManaHelpers
  end
end
