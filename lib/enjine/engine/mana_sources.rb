# frozen_string_literal: true

module Enjine
  class Engine
    # Mana the player could make (CR 106, 605): affordability of costs, mana abilities and their options,
    # restricted mana (CR 106.6), mana costs of mana abilities paid from the pool (CR 605.3a), and adding
    # mana to and emptying mana pools (CR 106.4).
    module ManaSources
      # Whether the cost could be paid with the mana pool plus untapped mana sources (CR 601.2g-h).
      # Each colored symbol needs mana of that color, a hybrid symbol mana of either of its colors
      # (CR 107.4e); generic is paid by anything left. `purpose` ({"spell" => id} or {"ability" => source})
      # lets restricted mana count where it may be spent (CR 106.6).
      def affordable?(index, cost, excluded_source, purpose = nil)
        return true if cost.nil? || cost.mana_value.zero?
        return false if @options_memo && cost.equivalents.all? { it.mana_value > mana_unit_bound(index) }

        covers?(cost, mana_units(index, excluded_source, purpose))
      end

      # Whether `units` can pay `cost`, a monocolored hybrid {2/B} as {B} or as {2} (CR 107.4e, 601.2b).
      def covers?(cost, units)
        cost.equivalents.any? { units.size >= it.mana_value && match_colored(it.requirements, units) }
      end

      # Every unit of mana the player could make: pool mana (one fixed type each), restricted pool mana
      # that may be spent on `purpose`, and one unit per untapped source, with the set of types it could
      # produce (a Treasure: any color).
      def mana_units(index, excluded_source, purpose = nil)
        pool_units(index, player(index).mana_pool, purpose) + source_units(index, [excluded_source], purpose) +
          convoke_units(index, purpose) + # CR 702.51a (Engine::AltCasting)
          waterbend_units(index, purpose, [excluded_source]) # CR 701.67a (Engine::Waterbending)
      end

      def pool_units(index, pool, purpose, restricted = player(index).restricted_mana)
        units = pool.flat_map { |type, n| Array.new([n, 0].max) { [type] } } +
                restricted.select { spendable?(it, purpose) }.map { [it["mana"].to_sym] }
        as_any_type(units, purpose)
      end

      # CR 609.4b: mana spent "as though it were mana of any type" can pay any symbol.
      def as_any_type(units, purpose) = purpose&.[]("any_type") ? units.map { Mana::TYPES } : units

      # Whether a restricted pool entry may be spent on `purpose` (CR 106.6).
      def spendable?(entry, purpose)
        entry["spend_only"].nil? || Mechanics::SpendOnly.from_data(entry["spend_only"]).allows?(self, purpose)
      end

      # One unit per untapped source not in `excluded`; a source that makes several mana ({C}{C})
      # gives that many units. A source of restricted mana counts only where that mana may be spent; one
      # whose ability costs mana isn't counted (it converts pool mana, CR 605.3a).
      def source_units(index, excluded, purpose = nil)
        by_source = Hash.new { |h, k| h[k] = [] }
        repeats = {}
        deferred = [] # tapping another permanent too (Engine::ManaHelpers)
        all_mana_sources(index).each do |id, ref|
          next if excluded.include?(id)

          ability = chars(id).ability(ref)
          next if ability.mana_cost || (ability.spend_only && !ability.spend_only.bound(self, id).allows?(self, purpose))
          next if (granter = tapped_granter(ref, ability)) && excluded.include?(granter)
          next deferred << [id, ref, ability] if ManaHelpers.helper_cost(ability.costs)

          # Abilities that tap the permanent granting them (CR 602.2b) make mana once among them all.
          by_source[granter ? "granter:#{granter}" : id].concat(ability.outcomes(self, object(id)))
          # CR 605.3a: one without {T} whose costs only remove counters from it can be activated again
          repeats[id] = [repeats.fetch(id, 1), ability.repeats(object(id), mana_ability_costs(ref, ability))].max unless granter
        end
        add_mana_helper_units!(index, by_source, deferred, excluded) unless deferred.empty?
        units = by_source.flat_map do |key, options|
          Array.new(options.map(&:size).max.to_i * repeats.fetch(key, 1)) { options.flatten.uniq }
        end
        as_any_type(units, purpose)
      end

      # A mana ability without {T} that removes counters from its source can be activated again after this activation
      # (ManaAbility#repeats, CR 605.3a): the units of mana those later activations could add.
      def units_after_activating(id, ref, ability)
        left = ability.repeats(object(id), mana_ability_costs(ref, ability)) - 1
        return [] unless left.positive? && ability.spend_only.nil?

        outcomes = ability.outcomes(self, object(id))
        Array.new(left * outcomes.map(&:size).max.to_i) { outcomes.flatten.uniq }
      end

      # Bipartite matching (augmenting paths): can every colored or hybrid symbol (the list of types
      # that can pay it) get its own unit?
      def match_colored(symbols, units)
        owner = Array.new(units.size)
        symbols.each_index.all? { |s| augment(s, symbols, units, owner, Array.new(units.size, false)) }
      end

      def augment(symbol, symbols, units, owner, seen)
        units.each_index.any? do |u|
          next false if seen[u] || !units[u].intersect?(symbols[symbol])

          seen[u] = true
          next false unless owner[u].nil? || augment(owner[u], symbols, units, owner, seen)

          owner[u] = symbol
          true
        end
      end

      # Every activatable mana ability [id, ability_index] the player controls. Memoized only
      # while legal options are being computed (state can't change then); recomputed otherwise.
      def all_mana_sources(index)
        return scan_mana_sources(index) unless @options_memo

        @options_memo[index] ||= scan_mana_sources(index)
      end

      def scan_mana_sources(index)
        out = []
        state.battlefield.each do |id|
          obj = object(id)
          next unless obj.controller == index && !mana_abilities_forbidden?(obj) # Engine::Rules

          chars(obj).mana_abilities.each { |inst| out << [id, inst.ref] if mana_ability_usable?(obj, inst) }
        end
        out
      end

      # CR 602.5b: "Activate only once each turn" counts on the source, as for other activated abilities.
      def mana_ability_usable?(obj, inst)
        per_turn = inst.ability.per_turn
        (per_turn.nil? || activations_this_turn(obj, inst.ref) < per_turn) &&
          inst.ability.activatable?(self, obj, mana_ability_costs(inst.ref, inst.ability))
      end

      # A mana ability's costs, those naming the permanent that granted it bound to it ("tap the granter", CR 602.2b,
      # 607.1a; Engine::Casting#granter_costs).
      def mana_ability_costs(ref, ability) = granter_costs(ability.costs, AbilityLayers.granted_parts(ref)&.last)

      # The permanent a granted mana ability taps besides its source ({"tap": "granter"}), or nil.
      def tapped_granter(ref, ability)
        return nil unless ability.costs.any?(Mechanics::Costs::TapGranter)

        mana_ability_costs(ref, ability).find { it.is_a?(Mechanics::Costs::TapGranter) }&.granter
      end

      # Activation options for mana abilities: one per source, or one per mana it could add when the
      # mana is chosen as it's activated (`mana`: e.g. "{G}{G}", CR 605.3b).
      def mana_activation_options(sources)
        sources.flat_map do |id, ref|
          ability = chars(id).ability(ref)
          options = if ability.choice?
                      ability.outcomes(self, object(id)).map { { type: "activate_mana", object: id, ability: ref, mana: Mana.symbols(it) } }
                    else
                      [{ type: "activate_mana", object: id, ability: ref }]
                    end
          with_mana_helpers(options, id, ref, ability) # `tap`: the permanent tapped for its cost (Engine::ManaHelpers)
        end
      end

      # CR 605.3: pay the ability's costs and add its mana immediately. Shared by priority and payment.
      # `mana`: the mana chosen as it was activated (an option's "mana"). Restricted mana keeps its
      # restriction in the pool (CR 106.6).
      def activate_mana_ability!(index, id, ability_ref, mana = nil, helper = nil)
        obj = object(id)
        ability = chars(obj).ability(ability_ref) or raise ArgumentError, "#{id} has no ability #{ability_ref}"
        costs = mana_ability_costs(ability_ref, ability)
        check_mana_helper!(obj, costs, helper) # Engine::ManaHelpers
        chosen = mana && Mana.parse_produce(mana, [], "mana")
        from = mana_provenance(id) # before a cost sacrifices it (a Treasure)
        record_activation!("source" => id, "ability" => ability_ref) if ability.per_turn
        pay_from_pool!(index, ability.mana_cost, id) if ability.mana_cost
        Mechanics::Costs.payment_order(costs).map(&:first).each do |cost| # CR 601.2h
          if cost.is_a?(Mechanics::Costs::TapPermanents) then tap!(object(helper)) # the chosen helper (CR 602.2b)
          elsif cost.respond_to?(:pay_at_once!) then cost.pay_at_once!(self, obj)
          else cost.pay!(self, obj)
          end
        end
        produced = chosen || ability.outcomes(self, obj).first # CR 605.3b: a fixed amount is counted as it resolves
        add_mana!(index, produced, id, restriction: ability.spend_only&.bound(self, id)&.data, from: from)
        add_mana_ability_counters!(index, obj, ability)
      end

      # "Add {C}. Put a point counter on this" (CR 605.1a, 122.1): the counters go on the source if it's still there.
      def add_mana_ability_counters!(index, obj, ability)
        kind, amount = ability.add_counters
        add_counters!(obj, kind, amount, by_player: index) if kind && state.battlefield.include?(obj.id)
      end

      # Whether the mana in the pool (unrestricted) can pay `cost` (a mana ability's mana cost, CR 605.3a).
      def pool_covers?(index, cost)
        covers?(cost, player(index).mana_pool.flat_map { |type, n| Array.new(n) { [type] } })
      end

      # Pays a mana ability's mana cost from the pool: each colored or hybrid symbol with mana that keeps
      # the rest payable, then generic mana with colorless first, then the most plentiful color.
      def pay_from_pool!(index, cost, source)
        pool = player(index).mana_pool
        units = pool.flat_map { |type, n| Array.new(n) { type } }
        reqs = cost.requirements
        spent = reqs.each_with_index.map do |req, i|
          type = req.find do |t|
            at = units.index(t) or next false
            match_colored(reqs.drop(i + 1), units.dup.tap { it.delete_at(at) }.map { [it] })
          end
          units.delete_at(units.index(type))
          type
        end
        cost.generic.times do
          type = units.include?(:C) ? :C : units.tally.max_by { |_, n| n }.first
          spent << units.delete_at(units.index(type))
        end
        spent.each do |type|
          pool[type] -= 1
          emit Events::ManaPaid.new(player: name(index), mana: "{#{type}}", object: source)
        end
        trim_pool_sources!(player(index)) # mana spent on a mana ability: its source no longer matters
      end

      # ---- mana (CR 106) ----------------------------------------------------------

      # CR 106.4: mana goes into the pool. Mana with a spending restriction (CR 106.6), or that isn't lost as
      # steps end (`keep_until: "end_of_combat"`, CR 702.189a), is kept apart, one entry per mana. Mana made by
      # an artifact remembers its source ("if mana from a Treasure was spent", `from`: #mana_provenance): an
      # entry's "from", or for pool mana one PlayerState#pool_sources entry per mana.
      def add_mana!(index, produce, source, restriction: nil, keep_until: nil, from: mana_provenance(source))
        return if produce.empty?

        pl = player(index)
        if restriction || keep_until
          entry = { "spend_only" => restriction && Snapshot.deep_copy(restriction), "until" => keep_until, "from" => from }.compact
          produce.each { pl.restricted_mana << { "mana" => it.to_s }.merge(entry) }
        else
          produce.each { |type| pl.mana_pool[type] += 1 }
          produce.each { (pl.pool_sources ||= []) << { "mana" => it.to_s, "from" => from } } if from
        end
        emit Events::ManaAdded.new(player: name(index), mana: Mana.symbols(produce), source: source)
      end

      # Pool mana of `type` that remembers no source (CR 106.6): the mana of that type beyond the remembered.
      def unsourced_mana(player, type) = player.mana_pool[type.to_sym] - (player.pool_sources || []).count { it["mana"] == type.to_s }

      # Keeps no more remembered sources of a type than there is mana of it in the pool.
      def trim_pool_sources!(player)
        return if player.pool_sources.nil? || player.pool_sources.empty?

        kept = Hash.new(0)
        player.pool_sources = player.pool_sources.select { (kept[it["mana"]] += 1) <= player.mana_pool[it["mana"].to_sym] }
      end

      # Where mana comes from, when a spell may ask ("mana from a Treasure", CR 106.6): an artifact source that
      # isn't a land, as it is now (it may be sacrificed for the mana). Nil for other sources.
      def mana_provenance(source)
        obj = state.objects[source] or return nil
        c = chars(obj)
        return nil unless c.type?(:artifact) && !c.land?

        { "name" => c.name, "types" => c.types.map(&:to_s), "subtypes" => c.subtypes.map(&:to_s),
          "supertypes" => c.supertypes.map(&:to_s), "colors" => c.colors.map(&:to_s) }
      end

      # The characteristics a mana source had as it made the mana (#mana_provenance), to match a card spec.
      def self.source_chars(from)
        Enjine::Characteristics::FACE_DOWN.with(name: from["name"], types: from["types"].map(&:to_sym),
                                                subtypes: from["subtypes"].map(&:to_sym), supertypes: from["supertypes"].map(&:to_sym),
                                                colors: from["colors"].map(&:to_sym))
      end

      # Mana that stays as `step` ends: "until end of combat" mana through the combat steps (CR 702.189a).
      def self.mana_kept?(entry, step) = entry["until"] == "end_of_combat" && COMBAT_STEPS.include?(step)
      COMBAT_STEPS = %i[beginning_of_combat declare_attackers declare_blockers combat_damage].freeze

      # Whether such mana may be in the pool during `step` (it empties as end of combat ends).
      def self.mana_held?(entry, step) = mana_kept?(entry, step) || (entry["until"] == "end_of_combat" && step == :end_of_combat)

      def empty_mana_pools!
        state.players.each do |pl|
          kept = pl.restricted_mana.select { ManaSources.mana_kept?(it, state.step) }
          lost = pl.restricted_mana - kept
          next if pl.mana_pool.values.all?(&:zero?) && lost.empty?

          text = pl.mana_pool.flat_map { |type, n| ["{#{type}}"] * n }.join + lost.map { "{#{it["mana"]}}" }.join
          pl.mana_pool.transform_values! { 0 }
          pl.restricted_mana = kept
          pl.pool_sources = []
          emit Events::ManaEmptied.new(player: pl.name, mana: text)
        end
      end
    end

    include ManaSources
  end
end
