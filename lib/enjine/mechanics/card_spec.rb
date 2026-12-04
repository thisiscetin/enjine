# frozen_string_literal: true

module Enjine
  module Mechanics
    # A description of a card by its characteristics, for effects that look at cards in any
    # zone ("a basic land card", "a Swamp card", "an Aura or Equipment card"; CR 701.23a,
    # 702.29e). Data forms:
    #
    #   "card"                                          any card
    #   {"types": ["land"], "supertypes": ["basic"]}    every listed quality must match
    #   {"subtypes": ["swamp"]} / {"name": "Card Name"}
    #   {"not_types": ["creature", "land"]}             "noncreature, nonland card"
    #   {"permanent": true}                             "permanent card": any permanent card type (CR 110.4a)
    #   {"mana_value": {"at_most": 3}}                  also at_least / equal; each bound an amount (CR 202.3)
    #   {"colors": ["B"]}                               a black card: it has any of the listed colors (CR 105.2)
    #   {"color_count": {"equal": 1}}                   monocolored (1), multicolored (at least 2), colorless (0)
    #   {"any_of": [spec, spec, ...]}                   at least one spec must match
    #   {"keywords": ["flying"]}                        "a creature card with flying": any listed keyword (CR 702.1)
    #   {"not_subtypes": ["avatar"]}                    "a non-Avatar card"
    #   {"power": {"at_most": 1}}                       also toughness: its power/toughness as the card is (CR 208.1)
    #   {"layout": "adventure"}                         "a card that has an Adventure": the card's layout (CR 716,
    #                                                   CardDefinition::Faces)
    #   {"subtypes": "chosen"}                          of the creature type chosen for the source (CR 607.2d)
    #   {"name": "chosen"}                              with the card name chosen for the source or the resolving
    #                                                   spell (choose_card_name, CR 201.4, 607.2d)
    #   {"same_name_as": {"result": n}}                 the same name as a card effect n of the list moved ("cards
    #                                                   with that name", CR 201.2)
    #   {"same_name_as": filter}                        the same name as a permanent the filter matches, e.g. "a
    #                                                   legendary permanent you control" (CR 201.2a)
    # The chosen ones and same_name_as read the context (an EffectContext): the source's choices and its controller.
    class CardSpec
      KEYS = %w[types not_types subtypes supertypes name any_of permanent mana_value colors color_count keywords
                not_subtypes power toughness layout same_name_as].freeze
      SUBTYPE = /\A[a-z][a-z0-9_]*\z/
      # CR 110.4a: the permanent card types (battles have no primitive yet, so none matches that way).
      PERMANENT_TYPES = %i[artifact battle creature enchantment land planeswalker].freeze
      BOUNDS = %w[at_least at_most equal].freeze

      attr_reader :types, :not_types, :subtypes, :supertypes, :name, :any_of, :permanent, :mana_value, :colors, :color_count,
                  :keywords, :not_subtypes, :stats, :layout, :relations

      def self.build(data, errors, path)
        return ANY if data.nil? || data == "card"
        return (errors << "#{path}: must be \"card\" or an object (#{KEYS.join(", ")})") && ANY unless data.is_a?(Hash)

        data = data.transform_keys(&:to_s)
        Mechanics.check_keys(data, KEYS, errors, path)
        errors << "#{path}: needs at least one of #{KEYS.join(", ")}" if data.empty?
        chosen = data["subtypes"] == "chosen"
        named = data["name"] == "chosen"
        new(types: names(data, "types", :type, errors, path), supertypes: names(data, "supertypes", :supertype, errors, path),
            subtypes: chosen ? [] : subtype_list(data, errors, path), name: named ? nil : name_param(data, errors, path),
            any_of: alternatives(data, errors, path), not_types: names(data, "not_types", :type, errors, path),
            permanent: permanent_param(data, errors, path), mana_value: bounds_param(data, "mana_value", errors, path),
            colors: colors_param(data, errors, path), color_count: bounds_param(data, "color_count", errors, path),
            keywords: names(data, "keywords", :keyword, errors, path), not_subtypes: subtype_list(data, errors, path, "not_subtypes"),
            stats: %w[power toughness].to_h { [it, bounds_param(data, it, errors, path)] }.reject { |_, b| b.empty? },
            layout: layout_param(data, errors, path), relations: relations_param(data, chosen, errors, path))
      end

      def self.layout_param(data, errors, path)
        value = data["layout"]
        unless value.nil? || CardDefinition::Faces::LAYOUTS.include?(value)
          errors << "#{path}.layout: must be one of #{CardDefinition::Faces::LAYOUTS.join(", ")}"
        end
        value
      end

      # What the spec compares with its context: the chosen creature type, permanents to share a name with.
      def self.relations_param(data, chosen, errors, path)
        raw = data["same_name_as"]
        result = raw.is_a?(Hash) && raw.key?("result")
        same = raw && !result && Mechanics.build_entry(:filter, raw, errors, "#{path}.same_name_as")
        { "chosen_subtype" => (true if chosen), "chosen_name" => (true if data["name"] == "chosen"),
          "same_name_as" => same || nil, "same_name_as_result" => (result_index(raw, errors, path) if result) }.compact
      end

      # {"same_name_as": {"result": n}}: the name of a card an earlier effect of the list moved (CR 201.2, 400.7j).
      # Whether n names an earlier effect is known only where the spec is used; a later one matches nothing.
      def self.result_index(raw, errors, path)
        Mechanics.check_keys(raw, %w[result], errors, "#{path}.same_name_as")
        index = raw["result"]
        errors << "#{path}.same_name_as.result: must be an effect index (0 or more)" unless index.is_a?(Integer) && index >= 0
        index.to_i
      end

      def self.colors_param(data, errors, path)
        list(data, "colors", errors, path).filter_map do |raw|
          color = raw.to_s.upcase.to_sym
          next color if Mana::COLORS.include?(color)

          errors << "#{path}.colors: unknown color #{raw.inspect} (W, U, B, R, G)"
          nil
        end
      end

      def self.names(data, key, category, errors, path)
        list(data, key, errors, path).filter_map do |raw|
          name = raw.to_s.downcase.tr(" -", "__")
          next name.to_sym if Enjine.registry.fetch(category, name)

          errors << "#{path}.#{key}: unknown #{category} #{raw.inspect}"
          nil
        end
      end

      def self.subtype_list(data, errors, path, key = "subtypes")
        list(data, key, errors, path).filter_map do |raw|
          sub = raw.to_s.downcase.tr(" -", "__")
          next sub.to_sym if SUBTYPE.match?(sub)

          errors << "#{path}.#{key}: invalid subtype #{raw.inspect}"
          nil
        end
      end

      def self.list(data, key, errors, path)
        value = data.fetch(key, [])
        return value if value.is_a?(Array)

        errors << "#{path}.#{key}: must be a list"
        []
      end

      def self.name_param(data, errors, path)
        value = data["name"]
        errors << "#{path}.name: must be a card name" unless value.nil? || (value.is_a?(String) && !value.empty?)
        value.is_a?(String) ? value : nil
      end

      def self.alternatives(data, errors, path)
        return [] unless data.key?("any_of")

        specs = list(data, "any_of", errors, path)
        errors << "#{path}.any_of: must list at least two specs" if specs.size < 2
        specs.each_with_index.map { |spec, i| build(spec, errors, "#{path}.any_of[#{i}]") }
      end

      def self.permanent_param(data, errors, path)
        value = data["permanent"]
        errors << "#{path}.permanent: must be true" unless value.nil? || value == true
        value == true
      end

      # {"at_least"|"at_most"|"equal": amount}: each bound is an Amount, computed as the card is looked at.
      def self.bounds_param(data, key, errors, path)
        raw = data[key]
        return {} if raw.nil?

        unless raw.is_a?(Hash) && !raw.empty? && (raw.keys.map(&:to_s) - BOUNDS).empty?
          errors << "#{path}.#{key}: must be {\"at_least\"|\"at_most\"|\"equal\": amount}"
          return {}
        end
        raw.to_h { |bound, n| [bound.to_s, Amount.build(n, errors, "#{path}.#{key}.#{bound}", targets_count: 0)] }
      end

      def initialize(types: [], subtypes: [], supertypes: [], name: nil, any_of: [], not_types: [], permanent: false,
                     mana_value: {}, colors: [], color_count: {}, keywords: [], not_subtypes: [], stats: {}, layout: nil,
                     relations: {})
        @keywords = keywords.freeze
        @not_subtypes = not_subtypes.freeze
        @stats = stats.freeze
        @layout = layout
        @relations = relations.freeze
        @colors = colors.freeze
        @color_count = color_count.freeze
        @types = types.freeze
        @not_types = not_types.freeze
        @subtypes = subtypes.freeze
        @supertypes = supertypes.freeze
        @name = name
        @any_of = any_of.freeze
        @permanent = permanent
        @mana_value = mana_value.freeze
        freeze
      end

      # The spec without what it reads from its context (the chosen type, a shared name).
      def unrelated
        return self if relations.empty?

        CardSpec.new(types:, subtypes:, supertypes:, name:, any_of:, not_types:, permanent:, mana_value:, colors:, color_count:,
                     keywords:, not_subtypes:, stats:, layout:)
      end

      # True when the spec states no quality: "a card" (CR 701.23d).
      def any?
        types.empty? && not_types.empty? && subtypes.empty? && supertypes.empty? && name.nil? && any_of.empty? &&
          !permanent && mana_value.empty? && colors.empty? && color_count.empty? && keywords.empty? && not_subtypes.empty? &&
          stats.empty? && layout.nil? && relations.empty?
      end

      # Whether a card object matches, by its current characteristics (CR 109.3). `ctx` (an EffectContext)
      # computes mana value bounds given as amounts; without one, only fixed bounds can be met.
      def match?(engine, object, ctx = nil) = object.kind == "card" && chars_match?(engine, engine.chars(object), ctx)

      # Whether characteristics match (an object's, or remembered ones such as a mana source's, CR 106.6).
      def chars_match?(engine, chars, ctx = nil)
        types.all? { chars.type?(it) } && not_types.none? { chars.type?(it) } &&
          subtypes.all? { chars.subtypes.include?(it) } && supertypes.all? { chars.supertypes.include?(it) } &&
          (name.nil? || chars.name == name) && (!permanent || chars.types.intersect?(PERMANENT_TYPES)) &&
          (colors.empty? || colors.intersect?(chars.colors)) && bounded?(mana_value, chars.mana_cost&.mana_value.to_i, engine, ctx) &&
          bounded?(color_count, chars.colors.size, engine, ctx) && (any_of.empty? || any_of.any? { it.chars_match?(engine, chars, ctx) }) &&
          other_qualities?(engine, chars, ctx) && (relations.empty? || related?(engine, chars, ctx))
      end

      # Keywords (CR 702.1), non-subtypes and power/toughness (CR 208.1; a "*" with no value is 0 off the battlefield,
      # CR 208.2b).
      def other_qualities?(engine, chars, ctx)
        (keywords.empty? || keywords.any? { chars.keyword?(it) }) && not_subtypes.none? { chars.subtypes.include?(it) } &&
          stats.all? { |stat, bounds| bounded?(bounds, chars.public_send(stat).to_i, engine, ctx) } &&
          (layout.nil? || engine.catalog[chars.name]&.layout == layout) # the card a name stands for (CR 201.2)
      end

      def to_s
        return "#{any_of.map { it.to_s.delete_suffix(" card") }.join(" or ")} card" unless any_of.empty?
        return "card named #{name}" if name

        text = (type_words.map { it.to_s.tr("_", " ") } + ["card"]).join(" ") + quality_words
        text += " with the same name as a #{relations["same_name_as"]}" if relations["same_name_as"]
        text += " with the same name as the card from effect ##{relations["same_name_as_result"] + 1}" if relations["same_name_as_result"]
        text += " with the chosen name" if relations["chosen_name"]
        bounds = { "mana value" => mana_value, "number of colors" => color_count, "power" => stats["power"] || {},
                   "toughness" => stats["toughness"] || {} }.reject { |_, b| b.empty? }
        return text if bounds.empty?

        "#{text} with #{bounds.map { |what, b| "#{what} #{b.map { |bound, n| "#{bound.tr("_", " ")} #{n}" }.join(" and ")}" }.join(", ")}"
      end

      # "nonland", "non-Avatar", colors, supertypes, subtypes (or "chosen-type"), types and "permanent".
      def type_words
        chosen = relations["chosen_subtype"] ? ["chosen-type"] : []
        words = not_types.map { "non#{it}" } + not_subtypes.map { "non-#{it.to_s.capitalize}" } + colors + supertypes +
                subtypes.map { it.to_s.capitalize } + chosen + types
        permanent ? words + ["permanent"] : words
      end

      # " with flying", " that has an Adventure".
      def quality_words
        text = keywords.empty? ? "" : " with #{keywords.join(" or ").tr("_", " ")}"
        return text unless layout

        "#{text} that has #{"aeiou".include?(layout[0]) ? "an" : "a"} #{layout.capitalize}"
      end

      private

      # The chosen creature type (CR 607.2d) and a shared name (CR 201.2a: an object with no name shares none); both
      # need the context.
      def related?(engine, chars, ctx)
        return false unless ctx

        if relations["chosen_subtype"]
          chosen = Filters.chosen_memory(engine, ctx.source, ctx)["chosen_type"]
          return false unless chosen && chars.subtypes.include?(chosen.to_sym)
        end
        if relations["chosen_name"] # "a card with the chosen name" (CR 201.4): nothing matches before a name is chosen
          named = Filters.chosen_memory(engine, ctx.source, ctx)["chosen_name"]
          return false unless named && chars.name == named
        end
        return result_names(engine, ctx).include?(chars.name) if relations["same_name_as_result"]

        filter = relations["same_name_as"] or return true
        !chars.name.to_s.empty? && engine.state.battlefield.any? do
          filter.match_for?(engine, it, ctx.controller, ctx.source) && engine.chars(it).name == chars.name
        end
      end

      # The names of the cards effect n moved, as they are now, or as the card they were once they've moved again
      # (CR 400.7); an object with no name shares none (CR 201.2a).
      def result_names(engine, ctx)
        Array(ctx.results&.[](relations["same_name_as_result"])).filter_map do |id|
          obj = engine.state.objects[id]
          card = obj ? nil : ctx.result_cards&.[](id)
          name = obj ? engine.chars(obj).name : card && engine.catalog.fetch(card).printed_characteristics.name
          name unless name.to_s.empty?
        end
      end

      # CR 202.3: a card's mana value (0 without a mana cost, CR 202.3a), or its number of colors (CR 105.2), within
      # the bounds.
      def bounded?(bounds, value, engine, ctx)
        bounds.all? do |bound, amount|
          n = ctx ? amount.value(engine, ctx) : fixed(amount)
          next false if n.nil?

          { "at_least" => value >= n, "at_most" => value <= n, "equal" => value == n }.fetch(bound)
        end
      end

      def fixed(amount) = amount.is_a?(Amount::Fixed) ? amount.n : nil
    end

    # "card": any card.
    CardSpec::ANY = CardSpec.new
  end
end
