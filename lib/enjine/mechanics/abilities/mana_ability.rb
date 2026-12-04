# frozen_string_literal: true

require_relative "../keywords/alternative_costs"

module Enjine
  module Mechanics
    # "Spend this mana only to cast [quality] spells or activate abilities of [quality] sources" (CR 106.6):
    # a restriction on mana, kept with that mana in the pool. Data:
    #   {"spells": card spec, "abilities": card spec}   at least one; "card" matches every spell or source
    # The spec is matched against the spell being cast or the source of the ability being activated. Mana
    # paid for a cost while a spell or ability resolves (CR 118.12) is neither, so restricted mana can't pay it.
    # `from` / `not_from` a zone limit the spells to those cast from (not from) it ("spend this mana only to cast
    # a spell from anywhere other than your hand": {"not_from": "hand"}; CR 601.2a); alone, they mean spells.
    # A spec of `"subtypes": "chosen"` reads the creature type chosen for the mana's source (CR 607.2d) as the mana is
    # made (#bound), so the mana keeps that restriction once in the pool, wherever the source goes (CR 106.6).
    # `"cant_be_countered": true`: a spell cast with this mana can't be countered (Cavern of Souls, CR 106.6, 101.2).
    class SpendOnly
      KEYS = (%w[spells abilities cant_be_countered] + CastFrom::KEYS).freeze
      SPECS = %w[spells abilities].freeze

      attr_reader :data

      def self.build(data, errors, path)
        unless data.is_a?(Hash) && !data.empty? && (data.keys.map(&:to_s) - KEYS).empty?
          errors << "#{path}: must be {\"spells\": card spec, \"abilities\": card spec, \"from\" | \"not_from\": zone} " \
                    "(at least one)"
          return nil
        end
        data = data.transform_keys(&:to_s)
        zones = CastFrom.build(data, errors, path)
        specs = data.slice(*SPECS).to_h { |key, spec| [key, CardSpec.build(spec, errors, "#{path}.#{key}")] }
        specs["spells"] ||= CardSpec.build("card", errors, path) if data.keys.intersect?(CastFrom::KEYS)
        check_rider(data, specs, errors, path)
        new(data, specs, zones)
      end

      def self.check_rider(data, specs, errors, path)
        return unless data.key?("cant_be_countered")

        errors << "#{path}.cant_be_countered: must be true" unless data["cant_be_countered"] == true
        errors << "#{path}.cant_be_countered: needs \"spells\" (it applies to a spell cast with the mana)" unless specs["spells"]
      end

      # The restriction kept on pool mana (plain data, CR 106.6), rebuilt once per distinct data.
      def self.from_data(data)
        (@cache ||= {})[data] ||= build(data, [], "spend_only")
      end

      def initialize(data, specs, zones = CastFrom.new(nil, nil))
        @data = Snapshot.deep_copy(data).freeze
        @specs = specs.freeze
        @zones = zones
        @chosen = specs.values.any? { it.relations["chosen_subtype"] }
        freeze
      end

      # "A spell cast with this mana can't be countered" (CR 106.6, 101.2): Engine::Payment#pay_mana! marks the spell.
      def cant_be_countered? = @data["cant_be_countered"] == true

      # Whether a spent pool entry (restricted mana, or nil) carries that rider.
      def self.uncounterable?(entry) = !entry&.[]("spend_only").nil? && from_data(entry["spend_only"]).cant_be_countered?

      # The restriction of mana made by `source`: "of the chosen type" becomes the creature type chosen for it now
      # (CR 607.2d), so mana in the pool keeps it (CR 106.6). With no type chosen, "chosen" stays and matches nothing
      # (CardSpec reads no choice without a context).
      def bound(engine, source)
        return self unless @chosen

        type = engine.state.objects[source]&.memory&.[]("chosen_type") or return self
        SpendOnly.from_data(@data.to_h do |key, spec|
          next [key, spec] unless SPECS.include?(key) && spec.is_a?(Hash) && spec["subtypes"] == "chosen"

          [key, spec.merge("subtypes" => [type])]
        end)
      end

      # `purpose`: {"spell" => id} for a spell being cast, {"ability" => source id} for an ability being
      # activated, nil for anything else.
      def allows?(engine, purpose)
        return false if purpose.nil?

        spell = purpose.key?("spell")
        spec = spell ? @specs["spells"] : @specs["abilities"]
        ref = purpose["spell"] || purpose["ability"]
        obj = ref.is_a?(GameObject) ? ref : engine.state.objects[ref] # a card outside the game is its stand-in
        !spec.nil? && !obj.nil? && spec.match?(engine, obj) && (!spell || @zones.match?(engine.cast_origin(obj)))
      end

      def to_s
        parts = []
        parts << "cast #{"#{@specs["spells"]} " unless @specs["spells"].any?}spells#{@zones}" if @specs["spells"]
        parts << "activate abilities of #{@specs["abilities"]}s" if @specs["abilities"]
        "spend this mana only to #{parts.join(" or ")}#{", and that spell can't be countered" if cant_be_countered?}"
      end
    end

    module Abilities
      # Activated mana ability (CR 605). Resolves immediately, never uses the stack. It adds the fixed
      # mana in `produce` (`amount` times), or `amount` mana of colors chosen as it is activated
      # (CR 605.3b, 106.1a): all of one color (`color: "any_one"`) or each separately (`"any"`).
      class ManaAbility < Primitive
        COLORS = Mana::COLORS.map(&:to_s).freeze
        CHOICES = %w[any_one any chosen].freeze

        primitive :ability, :mana,
                  description: "An activated mana ability: pay the cost, add the mana to your mana pool " \
                               "immediately. It does not use the stack and can be activated whenever you " \
                               "have priority. `produce`: the fixed mana (`amount` times). Or `color`: " \
                               "`amount` mana (default 1) of one color you choose as you activate it " \
                               "(`\"any_one\"`) or in any combination of colors (`\"any\"`); `colors` limits " \
                               "the choice. `\"chosen\"`: of the color chosen as this entered (choose_color). " \
                               "`spend_only` restricts how the mana can be spent (a spec of `\"subtypes\": \"chosen\"`: the creature " \
                               "type chosen as this entered; `\"cant_be_countered\": true`: a spell cast with it can't be " \
                               "countered). `only_if`: \"Activate only if ...\". " \
                               "`limit: \"once_each_turn\"`: \"Activate only once each turn.\" `add_counters`: it also " \
                               "puts counters on its own source (\"Add {C}. Put a point counter on this\"). A " \
                               "`tap_permanents` cost (count 1) taps another permanent you choose as you activate it " \
                               "(\"{T}, Tap an untapped creature you control\"): each activation option names it (`tap`).",
                  rules: %w[605.1a 605.3a 605.3b 106.1a 106.4 106.6 607.2d 602.5b 122.1 101.2 602.2b 302.6],
                  params: { "cost" => "list of costs (e.g. [\"tap\"])",
                            "produce" => "mana symbols added, e.g. \"{G}\" or \"{C}{C}\"",
                            "amount" => "amount (default 1; with produce: how many times)",
                            "color" => CHOICES.join(" | "), "colors" => "list of colors to choose from (default all five)",
                            "spend_only" => "{\"spells\": card spec, \"abilities\": card spec, \"from\" | \"not_from\": zone, " \
                                            "\"cant_be_countered\": true}",
                            "only_if" => "condition: it can be activated only while it holds (CR 602.5b)",
                            "limit" => "\"once_each_turn\" (CR 602.5b)",
                            "add_counters" => "{\"counter\": name, \"amount\": integer (default 1)}: put on this permanent" },
                  example: { "mana" => { "cost" => ["tap"], "produce" => "{C}" } }

        attr_reader :costs, :produce, :color, :colors, :amount, :spend_only

        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, %w[cost produce amount color colors spend_only only_if limit add_counters], errors, path)
          costs = build_costs(Mechanics.fetch_param(params, :cost), errors, path)
          raw = Mechanics.fetch_param(params, :produce)
          color = Mechanics.fetch_param(params, :color)
          errors << "#{path}: needs exactly one of produce, color" unless raw.nil? ^ color.nil?
          produce = raw && Mana.parse_produce(raw, errors, "#{path}.produce")
          errors << "#{path}.color: must be one of #{CHOICES.join(", ")}" if color && !CHOICES.include?(color)
          raw_amount = Mechanics.fetch_param(params, :amount)
          amount = raw_amount.nil? ? nil : Amount.build(raw_amount, errors, "#{path}.amount", targets_count: 0)
          raw_spend = Mechanics.fetch_param(params, :spend_only)
          spend_only = raw_spend.nil? ? nil : SpendOnly.build(raw_spend, errors, "#{path}.spend_only")
          raw_if = Mechanics.fetch_param(params, :only_if)
          only_if = raw_if && Condition.build(raw_if, errors, "#{path}.only_if")
          new(costs.compact.freeze, produce, color: color, colors: build_colors(params, color, errors, path),
                                             amount: amount, spend_only: spend_only, only_if: only_if,
                                             per_turn: build_limit(params, errors, path),
                                             add_counters: build_add_counters(params, errors, path))
        end

        # "Put a point counter on this" as part of the effect (CR 605.1a: a mana ability may do more than add mana):
        # [counter, amount] or nil.
        def self.build_add_counters(params, errors, path)
          raw = Mechanics.fetch_param(params, :add_counters)
          return nil if raw.nil?

          amount = raw.is_a?(Hash) ? raw.fetch("amount", 1) : nil
          if raw.is_a?(Hash) && (raw.keys - %w[counter amount]).empty? && raw["counter"].is_a?(String) &&
             !Counters.error(raw["counter"]) && amount.is_a?(Integer) && amount.positive?
            return [raw["counter"], amount].freeze
          end

          errors << "#{path}.add_counters: must be {\"counter\": counter name, \"amount\": integer >= 1}"
          nil
        end

        # CR 605.3a: a mana ability is paid for and resolves at once, so none of its costs can wait for a
        # choice, an announced X or a {2/B} paid one way or the other.
        def self.build_costs(raw, errors, path)
          unless raw.is_a?(Array) && !raw.empty?
            errors << "#{path}.cost: must be a non-empty list"
            return []
          end

          raw.each_with_index.map do |c, i|
            cost = Mechanics.build_entry(:cost, c, errors, "#{path}.cost[#{i}]")
            if cost.is_a?(Costs::OneOf)
              errors << "#{path}.cost[#{i}]: a mana ability's cost can't be a one_of (a choice between costs, CR 601.2b, " \
                        "isn't supported for mana abilities, which are paid for at once, CR 605.3a)"
            elsif cost.is_a?(Costs::TapPermanents)
              # "Tap an untapped creature you control": the permanent is named by the activation (Engine::ManaHelpers)
              errors << "#{path}.cost[#{i}]: a mana ability can tap only one other permanent (count 1)" unless cost.count == 1
            elsif choosing_cost?(cost)
              errors << "#{path}.cost[#{i}]: a mana ability's cost can't need a choice, X or {2/B}"
            end
            cost
          end
        end

        # "Remove a charge counter from this" needs no choice (Costs::RemoveCounters#at_once?).
        def self.choosing_cost?(cost)
          return false if cost.respond_to?(:at_once?) && cost.at_once?

          cost.respond_to?(:choices_needed) || (cost.respond_to?(:x?) && cost.x?) ||
            (cost.respond_to?(:mana_cost) && cost.mana_cost.hybrid.any? { Mana.mono_hybrid?(it) })
        end

        LIMITS = { "once_each_turn" => 1 }.freeze

        def self.build_limit(params, errors, path)
          limit = Mechanics.fetch_param(params, :limit)
          errors << "#{path}.limit: must be one of #{LIMITS.keys.join(", ")}" unless limit.nil? || LIMITS.key?(limit)
          LIMITS[limit]
        end

        def self.build_colors(params, color, errors, path)
          raw = Mechanics.fetch_param(params, :colors)
          return COLORS if raw.nil?
          if color && color != "chosen" && raw.is_a?(Array) && raw.size >= 2 && (raw - COLORS).empty? && raw.uniq == raw
            return raw.map(&:to_s).freeze
          end

          errors << "#{path}.colors: must list two or more colors (W U B R G), with color"
          COLORS
        end

        def initialize(costs, produce, color: nil, colors: COLORS, amount: nil, spend_only: nil, only_if: nil, per_turn: nil,
                       add_counters: nil)
          super()
          @add_counters = add_counters
          @per_turn = per_turn
          @costs = costs
          @produce = produce
          @color = color
          @colors = colors
          @amount = amount
          @spend_only = spend_only
          @only_if = only_if
          list = costs.select(&:mana?).map(&:mana_cost)
          @mana_cost = list.empty? ? nil : Mana.sum_costs(list)
          freeze
        end

        def mana_ability? = true
        def try_effects = []
        def kind = :mana
        def allowed_types = nil

        # A mana cost ("{1}, {T}: Add …") is paid from the mana already in the pool (CR 605.3a, 601.2g-h).
        # "Activate only if ..." (CR 602.5b) is checked for its controller. `bound`: its costs as they apply to this
        # instance (a granted ability's "tap the granter", Engine#mana_ability_costs).
        def activatable?(engine, object, bound = costs)
          return false if @only_if && !@only_if.true?(engine, EffectContext.new(object.controller, object.id, nil, nil))

          bound.all? { |c| c.is_a?(Costs::TapPermanents) || c.payable?(engine, object) } && engine.mana_helper?(object, bound) &&
            (mana_cost.nil? || engine.pool_covers?(object.controller, mana_cost))
        end

        # [counter, amount] it puts on its source as it resolves, or nil.
        attr_reader :add_counters

        # Tapping its source, the granter or another permanent (Engine::ManaHelpers) can be rewound (CR 734.1).
        def self.rewindable?(cost) = [Costs::Tap, Costs::TapGranter, Costs::TapPermanents].any? { cost.is_a?(it) }

        # One whose costs include more than {T} and mana (a sacrifice, life, a discard, removing counters) or that puts
        # counters on its source can't be undone (CR 734.1 rewinds only tapping and mana).
        def irreversible?
          !add_counters.nil? || costs.any? { !ManaAbility.rewindable?(it) && !it.mana? }
        end

        # How many times it could be activated in a row now, for affordability: once, unless every cost is removing
        # counters from it (no {T}, CR 605.3a), then as many times as the counters last.
        def repeats(object, bound = costs)
          return 1 if bound.empty? || !bound.all? { it.respond_to?(:at_once?) && it.at_once? }

          bound.map { it.times_payable(object) }.min
        end

        # How many times it may be activated each turn (nil: no limit, CR 602.5b); kept by Engine#record_activation!.
        attr_reader :per_turn

        # The sum of its mana costs, or nil.
        attr_reader :mana_cost

        # Whether the mana is chosen as it's activated (so each activation option names it).
        def choice? = !color.nil? && color != "chosen"

        # CR 607.2d: "one mana of the chosen color", chosen as the source entered (choose_color); none, no mana.
        def chosen_color(object) = object.memory["chosen_color"]&.to_sym

        # How much mana (or how many times `produce`) one activation adds now.
        def count(engine, object)
          return 1 if amount.nil?

          [amount.value(engine, EffectContext.new(object.controller, object.id, nil, [])), 0].max
        end

        # Every mana an activation could add now, each as a list of pool types (CR 605.3b). One entry
        # without a choice; with `any_one` one per color; with `any` one per combination of colors.
        def outcomes(engine, object)
          n = count(engine, object)
          return [Array(chosen_color(object)) * n] if color == "chosen"
          return [(produce || []) * n] unless choice?
          return [[]] if n.zero?

          picks = colors.map(&:to_sym)
          return picks.map { [it] * n } if color == "any_one"

          picks.repeated_combination(n).map(&:freeze)
        end

        def to_s
          what = if produce then "Add #{produce.map { "{#{it}}" }.join}#{" #{amount} times" if amount}"
                 elsif color == "chosen" then "Add #{amount || 1} mana of the chosen color"
                 else "Add #{amount || 1} mana of #{color == "any_one" ? "any one color" : "any combination of colors"}" \
                   "#{" (#{colors.join("/")})" unless colors == COLORS}"
                 end
          "#{costs.join(", ")}: #{what}.#{" #{spend_only.to_s.capitalize}." if spend_only}" \
            "#{" Put #{add_counters[1]} #{add_counters[0]} counter(s) on this." if add_counters}" \
            "#{" Activate only if #{@only_if}." if @only_if}#{" Activate only once each turn." if per_turn}"
        end
      end
    end
  end
end
