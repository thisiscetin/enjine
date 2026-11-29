# frozen_string_literal: true

module Enjine
  module Mechanics
    module Filters
      # Target filters (CR 115) and "each" selectors. A filter lists candidate
      # references in a deterministic order: players (seat order), then battlefield
      # order, then stack order (top first). References are object ids or "player:<name>".
      PLAYER_PREFIX = "player:"

      def self.player_ref(engine, index) = "#{PLAYER_PREFIX}#{engine.name(index)}"

      # "A spell or ability with a single target" (CR 115.7): it has exactly one target (one object or player).
      def self.single_target?(obj) = Array(obj.targets).flatten.compact.uniq.size == 1

      def self.player_index(engine, ref)
        return nil unless ref.is_a?(String) && ref.start_with?(PLAYER_PREFIX)

        engine.names.index(ref.delete_prefix(PLAYER_PREFIX))
      end

      # What is known about an object without computing its current characteristics: its printed
      # (or last known) characteristics, its counters and whether it is a token. `chosen`: the memory of
      # the object whose choice "the chosen color/type" refers to (CR 607.2d), when the filter needs one.
      # A filter matched on characteristics only (Facts) can't know who owns the object: `owner` there is an error,
      # never silently ignored (CR 108.3). Returns the filter.
      def self.without_owner!(filter, errors, path)
        errors << "#{path}: owner can't be used here yet" if filter.respond_to?(:owner) && filter.owner
        filter
      end

      # `status`: {"attacking" =>, "blocking" =>, "tapped" => bool} for a permanent on the battlefield, nil where unknown
      # (then a filter's status keys aren't checked).
      Facts = Data.define(:chars, :counters, :token, :chosen, :status) do
        def initialize(chars:, counters:, token:, chosen: nil, status: nil) = super
      end

      # The choices "the chosen ..." can refer to (CR 607.2d): the resolving spell's or ability's own
      # (an effect's "choose a creature type"), else its source's (an "as this enters" choice, CR 614.12).
      def self.chosen_memory(engine, source, ctx)
        own = engine.state.objects[source]&.memory || {}
        resolving = ctx && ctx.object != source ? engine.find_object(ctx.object)&.memory : nil
        resolving ? own.merge(resolving.select { |k, _| k.start_with?("chosen_") }) : own
      end

      # Base filter: subclasses define players? and match_object?.
      class Filter < Primitive
        def self.players?(_engine, _index, _controller) = false
        def self.match_object?(_engine, _object, _controller) = false
        def self.zone = :battlefield

        def self.candidates(engine, controller)
          players = engine.state.players.each_index.select { players?(engine, it, controller) }
                          .map { Filters.player_ref(engine, it) }
          objects = engine.state.public_send(zone).select { |id| match_object?(engine, engine.object(id), controller) }
          players + objects
        end

        def self.match?(engine, ref, controller)
          index = Filters.player_index(engine, ref)
          return players?(engine, index, controller) if index
          return false unless engine.state.objects.key?(ref)

          obj = engine.object(ref)
          obj.zone == zone && match_object?(engine, obj, controller)
        end

        # A bare filter is the class itself; parameters wrap it in a Restricted filter (see Restricted).
        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, Restricted::KEYS, errors, path)
          return self if params.empty?

          Restricted.build(self, params.transform_keys(&:to_s), errors, path)
        end

        def self.candidates_for(engine, controller, _source, **) = candidates(engine, controller)

        def self.match_for?(engine, ref, controller, _source, **) = match?(engine, ref, controller)

        def self.type?(engine, object, type) = object.kind == "card" && engine.chars(object).type?(type)

        # Whether an object with these card types matches.
        def self.matches_types?(types) = respond_to?(:card_types) ? types.intersect?(card_types) : true

        # For the layer pass, entering replacements and trigger subjects that left the battlefield:
        # a match on characteristics and counters only (Facts), never on current power/toughness.
        def self.matches_facts?(facts) = matches_types?(facts.chars.types)
        def self.live_keys = []
        def self.uses_chosen? = false
      end

      # A filter narrowed by restrictions (CR 115.1, 109.2), e.g.
      #   {"creature": {"controller": "you"}}            {"creature": {"other": true}}
      #   {"creature": {"owner": "you"}}                 "a creature you own" (CR 108.3); with controller: "you control but don't own"
      #   {"permanent": {"not": ["land"]}}               {"permanent": {"any_of": ["artifact", "creature"]}}
      #   {"creature": {"attacking": true}}              {"creature": {"power": {"at_least": 4}}}
      #   {"permanent": {"mana_value": {"at_most": 3}}}  {"creature": {"subtypes": ["human"]}}
      #   {"creature": {"supertypes": ["legendary"]}}    {"creature": {"not_supertypes": ["legendary"]}}
      #   {"creature": {"token": false}}                 {"permanent": {"counters": true}} / {"counters": "+1/+1"}
      #   {"creature": {"modified": true}}               {"spell": {"not": ["creature"]}}
      #   {"creature": {"attached_subtypes": ["communicator"]}}  with a Communicator attached to it (CR 301.5, 303.4)
      #   {"creature": {"keywords": ["flying"]}}         with flying (any listed); "not_keywords": without (CR 702.1)
      #   {"creature": {"subtypes": "chosen"}}           of the chosen creature type; also "colors", "types", "not",
      #                                                  "not_subtypes": "chosen" (CR 607.2d, see Filters.chosen_memory)
      #   {"land": {"name": "chosen"}}                   with the chosen card name (CR 201.4)
      #   {"creature": {"transformed": true}}            back face up (CR 701.27h); {"prepared": true} (CR 723.3a)
      #   {"creature": {"saddled": true}}                saddled this turn (CR 702.171b)
      #   {"creature": {"entered_this_turn": true}}      entered the battlefield this turn
      #   {"spell": {"single_target": true}}             a spell with a single target (CR 115.7)
      #   {"creature": {"color_count": {"equal": 1}}}    monocolored (1), multicolored ({"at_least": 2}), colorless (0)
      #                                                  (CR 105.2a-c); fixed integer bounds, matched like a color
      class Restricted
        TYPES = %w[artifact battle creature enchantment kindred land planeswalker instant sorcery].freeze
        BOOLEANS = %w[other attacking blocking tapped token modified transformed prepared saddled entered_this_turn
                      single_target].freeze
        RANGES = %w[power toughness mana_value].freeze
        TYPE_LISTS = %w[not any_of types].freeze
        NAME_LISTS = %w[subtypes not_subtypes supertypes not_supertypes attached_subtypes].freeze
        KEYWORD_LISTS = %w[keywords not_keywords].freeze
        KEYS = (%w[controller owner counters colors color_count name] + BOOLEANS + RANGES + TYPE_LISTS + NAME_LISTS + KEYWORD_LISTS).freeze
        # Lists that may be "chosen": the choice remembered under that memory key (CR 607.2d). "name" is only
        # "chosen" ("with the chosen name", CR 201.4).
        CHOSEN = { "colors" => "chosen_color", "types" => "chosen_card_type", "not" => "chosen_card_type",
                   "subtypes" => "chosen_type", "not_subtypes" => "chosen_type", "name" => "chosen_name" }.freeze
        # Status, not characteristics: a static ability may read them (they never depend on the layer pass, CR 613.8).
        STATUS = %w[attacking blocking tapped].freeze
        # Keys that need current characteristics or combat/tapped status: not usable in the layer pass.
        LIVE = %w[power toughness attacking blocking tapped attached_subtypes transformed prepared saddled
                  entered_this_turn single_target].freeze

        attr_reader :base

        def self.build(base, params, errors, path)
          controller = params["controller"]
          errors << "#{path}.controller: must be you or opponent" if controller && !%w[you opponent].include?(controller)
          errors << "#{path}.owner: must be you or opponent" unless [nil, "you", "opponent"].include?(params["owner"])
          validate_lists(params, errors, path)
          BOOLEANS.each do |key|
            errors << "#{path}.#{key}: must be true or false" unless params[key].nil? || [true, false].include?(params[key])
          end
          ranges = build_ranges(params, errors, path)
          counters = params["counters"]
          unless counters.nil? || [true, false].include?(counters) || Counters.valid?(counters)
            errors << "#{path}.counters: must be true, false or a counter name"
          end
          colors = params["colors"]
          unless colors.nil? || colors == "chosen" ||
                 (colors.is_a?(Array) && !colors.empty? && colors.all? { Mana::COLORS.include?(it.to_s.to_sym) })
            errors << "#{path}.colors: must be a non-empty list of W, U, B, R, G (any of them) or \"chosen\""
          end
          errors << "#{path}.name: must be \"chosen\"" unless [nil, "chosen"].include?(params["name"])
          new(base, params, ranges, color_count(params, errors, path))
        end

        def self.validate_lists(params, errors, path)
          validate_keywords(params, errors, path)
          TYPE_LISTS.each do |key|
            list = params[key]
            next if list.nil? || (list == "chosen" && CHOSEN.key?(key)) || (list.is_a?(Array) && (list - TYPES).empty?)

            errors << "#{path}.#{key}: must be a list of card types (#{TYPES.join(", ")})"
          end
          NAME_LISTS.each do |key|
            list = params[key]
            next if list.nil? || (list == "chosen" && CHOSEN.key?(key))

            supertypes = key.end_with?("supertypes")
            ok = list.is_a?(Array) && !list.empty? &&
                 list.all? { supertypes ? Enjine.registry.fetch(:supertype, it) : CardDefinition::SUBTYPE_FORMAT.match?(it.to_s) }
            errors << "#{path}.#{key}: must be a non-empty list of #{supertypes ? "supertypes" : "lowercase subtypes"}" unless ok
          end
        end

        # A keyword's registered name: "first strike" -> "first_strike".
        def self.keyword(name) = name.to_s.downcase.tr(" -", "__")

        # "with flying" / "without flying": keyword names as in a card's `keywords` (CR 702.1).
        def self.validate_keywords(params, errors, path)
          KEYWORD_LISTS.each do |key|
            list = params[key]
            next if list.nil?

            ok = list.is_a?(Array) && !list.empty? && list.all? { Enjine.registry.fetch(:keyword, Restricted.keyword(it)) }
            errors << "#{path}.#{key}: must be a non-empty list of keywords (e.g. [\"flying\"])" unless ok
          end
        end

        BOUNDS = %w[at_least at_most equal].freeze

        # {"at_least": n}, {"at_most": n} and/or {"equal": n}; each bound is an integer or a computed
        # amount ("mana value equal to the number of charge counters on it", CR 202.3, 608.2h). Returns
        # the bounds as Amounts.
        def self.validate_range(range, errors, path)
          unless range.is_a?(Hash) && !range.empty? && (range.keys - BOUNDS).empty?
            errors << "#{path}: must be {\"at_least\": n}, {\"at_most\": n} and/or {\"equal\": n} (n: an amount)"
            return {}
          end
          range.to_h { |key, n| [key, Amount.build(n, errors, "#{path}.#{key}", targets_count: 0, min: -1_000)] }
        end

        # "Monocolored" / "multicolored" / "colorless" (CR 105.2a-c): bounds on the number of colors, fixed integers
        # so the layer pass can match them (a characteristic, CR 105.2, not a live value).
        def self.color_count(params, errors, path)
          range = params["color_count"]
          return nil if range.nil?

          ok = range.is_a?(Hash) && !range.empty? && (range.keys - BOUNDS).empty? &&
               range.values.all? { it.is_a?(Integer) && it.between?(0, 5) }
          return range.transform_keys(&:to_s).freeze if ok

          errors << "#{path}.color_count: must be {\"at_least\": n}, {\"at_most\": n} and/or {\"equal\": n} (n: 0-5)"
          nil
        end

        def self.build_ranges(params, errors, path)
          RANGES.filter_map { |key| [key, validate_range(params[key], errors, "#{path}.#{key}")] if params.key?(key) }.to_h
        end

        def initialize(base, params, ranges = {}, color_count = nil)
          @base = base
          @color_count = color_count
          @controller = params["controller"]
          @other = params["other"] == true
          @params = params
          @chosen = CHOSEN.select { |key, _| params[key] == "chosen" }
          @lists = (TYPE_LISTS + NAME_LISTS).to_h { |key| [key, @chosen.key?(key) ? [] : Array(params[key]).map(&:to_sym)] }
          KEYWORD_LISTS.each { |key| @lists[key] = Array(params[key]).map { Restricted.keyword(it).to_sym } }
          @colors = params["colors"].is_a?(Array) ? params["colors"].map(&:to_sym) : nil
          @ranges = ranges.freeze
          @computed = ranges.values.any? { |range| range.values.any? { !it.is_a?(Amount::Fixed) } }
          freeze
        end

        def primitive_name = base.primitive_name
        def uses_chosen? = !@chosen.empty?
        # Who must own it (CR 108.3); the layer pass checks it too (Abilities::Static#owner_ok?).
        def owner = @params["owner"]

        # A computed bound depends on the game, so (like power) it isn't usable in the layer pass.
        def live_keys = LIVE.select { @params.key?(it) } + (@computed ? ["computed_range"] : [])

        def candidates(engine, controller) = candidates_for(engine, controller, nil)

        # `ctx`: the resolving spell's or ability's EffectContext, for computed range bounds (a source that
        # left the battlefield counts as it last existed, CR 608.2h).
        def candidates_for(engine, controller, source, ctx: nil)
          bounds = resolved_ranges(engine, controller, source, ctx)
          base.candidates_for(engine, controller, source, ctx: ctx).select { allowed?(engine, it, controller, source, bounds, ctx) }
        end

        def match?(engine, ref, controller) = match_for?(engine, ref, controller, nil)

        def match_for?(engine, ref, controller, source, ctx: nil)
          base.match_for?(engine, ref, controller, source, ctx: ctx) &&
            allowed?(engine, ref, controller, source, resolved_ranges(engine, controller, source, ctx), ctx)
        end

        # Card types only.
        def matches_types?(types)
          base.matches_types?(types) && !types.intersect?(@lists["not"]) &&
            (@lists["any_of"].empty? || types.intersect?(@lists["any_of"])) && (@lists["types"] - types).empty?
        end

        def matches_facts?(facts) = base.matches_facts?(facts) && characteristics_ok?(facts) && status_facts_ok?(facts.status)

        # Attacking, blocking and tapped status from Facts (CR 506.4), when known.
        def status_facts_ok?(status)
          status.nil? || STATUS.all? { @params[it].nil? || status[it] == @params[it] }
        end

        def to_s
          words = []
          words << "another" if @other
          words << "attacking" if @params["attacking"]
          words << (@params["token"] ? "token" : "nontoken") unless @params["token"].nil?
          words.concat(status_words)
          words.concat(@lists["supertypes"]).concat(@lists["not_supertypes"].map { "non#{it}" })
          words << "non#{@lists["not"].join("/non")}" unless @lists["not"].empty?
          words.concat(@lists["types"] + @lists["subtypes"]).concat(@lists["not_subtypes"].map { "non-#{it}" })
          words.concat(chosen_words)
          words << (@lists["any_of"].empty? ? base.primitive_name.tr("_", " ") : @lists["any_of"].join(" or "))
          words.concat(ownership_words)
          words.concat(range_list_words)
          words << "with a #{@lists["attached_subtypes"].join(" or ")} attached" unless @lists["attached_subtypes"].empty?
          (words + [counter_words, ("with a single target" if @params["single_target"])] + keyword_words).compact.join(" ")
        end

        RANGE_WORDS = { "at_least" => "%s or greater", "at_most" => "%s or less", "equal" => "equal to %s" }.freeze
        private_constant :RANGE_WORDS

        private

        # "modified"; "transformed" / "untransformed", "prepared" / "unprepared" (CR 701.27h, 723.3a).
        def status_words
          words = @params["modified"] ? ["modified"] : []
          words += %w[transformed prepared saddled].reject { @params[it].nil? }.map { @params[it] ? it : "un#{it}" }
          words + { true => ["that entered this turn"], false => ["that didn't enter this turn"] }.fetch(@params["entered_this_turn"], [])
        end

        def ownership_words
          [{ "you" => "you control", "opponent" => "an opponent controls" }[@controller],
           { "you" => "you own", "opponent" => "an opponent owns" }[@params["owner"]]]
        end

        def range_list_words
          words = @ranges.map { |key, range| "with #{key.tr("_", " ")} #{range_words(range)}" }
          @color_count ? words << "with number of colors #{range_words(@color_count)}" : words
        end

        def range_words(range) = range.map { |k, n| format(RANGE_WORDS.fetch(k), n) }.join(" and ")

        def chosen_words = @chosen.keys.map { "#{"non-" if it.start_with?("not")}chosen-#{it.delete_prefix("not_")}" }

        def keyword_words
          [("with #{@lists["keywords"].join(" or ")}" unless @lists["keywords"].empty?),
           ("without #{@lists["not_keywords"].join(" or ")}" unless @lists["not_keywords"].empty?)]
        end

        def counter_words
          case @params["counters"]
          when true then "with a counter on it"
          when false then "with no counters on it"
          when String then "with a #{@params["counters"]} counter on it"
          end
        end

        # The range bounds as numbers, computed once per query. Without a resolving context (a target
        # being chosen) the filter's source stands for "it".
        def resolved_ranges(engine, controller, source, ctx)
          return @ranges.transform_values { |range| range.transform_values(&:n) } unless @computed

          ctx ||= EffectContext.new(controller, source, source, [], [])
          @ranges.transform_values { |range| range.transform_values { it.value(engine, ctx) } }
        end

        def allowed?(engine, ref, controller, source, bounds, ctx)
          return false if @other && ref == source

          index = Filters.player_index(engine, ref)
          owner = index || engine.state.objects[ref]&.controller
          return false if @controller && (@controller == "you") != (owner == controller)
          return true if index
          return false if @params["owner"] && (@params["owner"] == "you") != (engine.object(ref).owner == controller) # CR 108.3

          object_allowed?(engine, ref, bounds, uses_chosen? ? Filters.chosen_memory(engine, source, ctx) : nil)
        end

        def object_allowed?(engine, ref, bounds, chosen)
          obj = engine.object(ref)
          current = engine.chars(ref)
          facts = Facts.new(chars: current, counters: obj.counters, token: engine.token?(obj), chosen: chosen)
          return false unless characteristics_ok?(facts) && status_ok?(engine, obj)
          return false if @params["modified"] == true && !modified?(engine, obj)
          return false unless attached_ok?(engine, obj)

          bounds.all? { |key, range| in_range?(stat(engine, obj, key), range) }
        end

        # Types, subtypes, supertypes, keywords, the chosen values, token-ness, counters and printed mana
        # value (CR 109.3, 122, 202.3).
        def characteristics_ok?(facts)
          c = facts.chars
          return false unless chosen_ok?(c, facts.chosen)
          return false unless matches_types?(c.types) && (@lists["subtypes"].empty? || c.subtypes.intersect?(@lists["subtypes"]))
          return false if c.subtypes.intersect?(@lists["not_subtypes"]) || c.supertypes.intersect?(@lists["not_supertypes"])
          return false unless (@lists["supertypes"] - c.supertypes).empty?
          return false if @colors && !c.colors.intersect?(@colors) # CR 105.2
          return false if @color_count && !in_range?(c.colors.size, @color_count) # CR 105.2a-c
          return false unless keywords_ok?(c.keywords)
          return false if !@params["token"].nil? && facts.token != @params["token"]
          return false if @params["modified"] == false && Counters.any?(facts.counters)

          counters_ok?(facts.counters)
        end

        # Current keywords (CR 702.1): granted ones and keyword counters count.
        def keywords_ok?(keywords)
          (@lists["keywords"].empty? || keywords.intersect?(@lists["keywords"])) && !keywords.intersect?(@lists["not_keywords"])
        end

        # "Of the chosen color/type" (CR 607.2d): nothing matches while nothing was chosen, and "not of
        # the chosen type" then excludes nothing.
        def chosen_ok?(chars, memory)
          @chosen.all? do |key, memory_key|
            value = memory&.[](memory_key)
            have = case key
                   when "colors" then chars.colors
                   when "types", "not" then chars.types
                   when "name" then [chars.name.to_sym]
                   else chars.subtypes
                   end
            hit = !value.nil? && have.include?(value.to_sym)
            key.start_with?("not") ? !hit : hit
          end
        end

        def counters_ok?(counters)
          case (wanted = @params["counters"])
          when nil then true
          when true, false then Counters.any?(counters) == wanted
          else counters.fetch(wanted, 0).positive?
          end
        end

        def status_ok?(engine, obj)
          return false if !@params["attacking"].nil? && engine.attackers.key?(obj.id) != @params["attacking"]
          return false if !@params["blocking"].nil? && engine.state.blockers.key?(obj.id) != @params["blocking"]
          return false if !@params["transformed"].nil? && engine.transformed?(obj) != @params["transformed"] # CR 701.27h
          return false if !@params["prepared"].nil? && engine.prepared?(obj) != @params["prepared"] # CR 723.3a
          return false if !@params["saddled"].nil? && engine.saddled?(obj) != @params["saddled"] # CR 702.171b
          return false if !@params["entered_this_turn"].nil? && engine.entered_this_turn?(obj) != @params["entered_this_turn"]
          return false if !@params["single_target"].nil? && Filters.single_target?(obj) != @params["single_target"]

          @params["tapped"].nil? || obj.tapped == @params["tapped"]
        end

        # "With a [subtype] attached to it": an Aura, Equipment or other permanent attached to it has one.
        def attached_ok?(engine, obj)
          wanted = @lists["attached_subtypes"]
          wanted.empty? || engine.attachments_of(obj.id).any? { engine.chars(it).subtypes.intersect?(wanted) }
        end

        # CR 700.9: a permanent is modified if it has counters, is equipped, or is enchanted by an Aura
        # its controller controls (Engine#modifying_attachment?, CR 301.5, 303.4).
        def modified?(engine, obj)
          Counters.any?(obj.counters) || engine.modifying_attachment?(obj)
        end

        # Current power/toughness (CR 208.3) and mana value (CR 202.3; 0 without a mana cost, 202.3a; Amount.mana_value).
        def stat(engine, obj, key)
          case key
          when "power" then engine.power(obj)
          when "toughness" then engine.toughness(obj)
          else Amount.mana_value(engine, obj)
          end
        end

        def in_range?(value, range)
          (range["at_least"].nil? || value >= range["at_least"]) && (range["at_most"].nil? || value <= range["at_most"]) &&
            (range["equal"].nil? || value == range["equal"])
        end
      end
    end
  end
end
