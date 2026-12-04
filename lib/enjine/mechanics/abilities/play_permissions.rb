# frozen_string_literal: true

module Enjine
  module Mechanics
    # A card filter for cards outside the battlefield: a CardSpec (`for`) plus card types the card must
    # not have (`not_types`, "a nonland card", "a noncreature spell").
    class CardFilter
      def self.build(params, errors, path)
        spec = CardSpec.build(Mechanics.fetch_param(params, :for), errors, "#{path}.for")
        raw = Mechanics.fetch_param(params, :not_types) || []
        unless raw.is_a?(Array) && raw.all? { Enjine.registry.fetch(:type, it.to_s) }
          errors << "#{path}.not_types: must be a list of card types"
          raw = []
        end
        new(spec, raw.map(&:to_sym))
      end

      def initialize(spec, not_types)
        @spec = spec
        @not_types = not_types.freeze
        freeze
      end

      def match?(engine, obj) = @spec.match?(engine, obj) && !engine.chars(obj).types.intersect?(@not_types)

      def to_s
        words = @not_types.map { "non#{it}" }
        words.empty? ? @spec.to_s : "#{words.join(" ")} #{@spec}"
      end
    end

    # "If that spell would be put into a graveyard, exile it instead" (CR 614.1a), a rider of a permission or of
    # casting while an effect resolves: `"exile_instead": true`, or a card spec the spell must match ("if an
    # instant or sorcery spell cast this way would be put into your graveyard"). Kept as plain data in the play
    # method and checked as the spell becomes cast (Engine::Permissions#finish_cast_method!).
    module ExileInstead
      module_function

      # The rider's data from `params` (true or a card spec), or nil without one.
      def build(params, errors, path)
        raw = Mechanics.fetch_param(params, :exile_instead)
        return nil if raw.nil? || raw == false
        return true if raw == true

        CardSpec.build(raw, errors, "#{path}.exile_instead")
        raw
      end

      def applies?(engine, data, spell) = data == true || CardSpec.build(data, [], "exile_instead").match?(engine, spell)
      def words(data) = "exile it#{" (#{CardSpec.build(data, [], "")})" unless data == true} instead of a graveyard"
    end

    module Abilities
      # A card's own permission to be cast from a zone other than the hand (CR 113.6e-f, 601.3), or a
      # permanent's static permission for its controller's cards in a zone, possibly limited to once per
      # turn (CR 604.1). Offered as cast / play_land options with a `via`.
      class PlayFrom < Primitive
        ZONES = %w[graveyard exile library_top outside].freeze
        PLAYS = %w[cast play].freeze

        primitive :ability, :play_from,
                  description: "With `cards: \"self\"` (default): its owner may cast this card from `zone` (the " \
                               "ability functions there). With a card spec: while this permanent is on the " \
                               "battlefield, its controller may play their own matching cards from `zone`, or from " \
                               "any of `zones` (\"outside\": cards they own outside the game, the deck's `outside` " \
                               "list, CR 400.11a). `play`: \"cast\" (spells only, default) or \"play\" (lands too, " \
                               "using a land play). `once_each_turn`: once during each of your turns, one use shared " \
                               "by all its zones. `enters_with`: a permanent spell cast this way enters with these " \
                               "counters. Timing and costs are the usual ones.",
                  rules: %w[601.3 113.6e 113.6f 305.1 401.5 122.1 614.12 400.11a 400.11b 108.3],
                  params: { "zone" => ZONES.join(" | "), "zones" => "list of zones (instead of `zone`)",
                            "cards" => "\"self\" or a card spec", "play" => PLAYS.join(" | "),
                            "once_each_turn" => "boolean", "enters_with" => "{counter name: n}" },
                  example: { "play_from" => { "zone" => "graveyard", "enters_with" => { "finality" => 1 } } }

        attr_reader :zones, :cards, :play, :once, :enters_with

        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, %w[zone zones cards play once_each_turn enters_with], errors, path)
          zones = zones_param(params, errors, path)
          play = Mechanics.fetch_param(params, :play) || "cast"
          errors << "#{path}.play: must be one of #{PLAYS.join(", ")}" unless PLAYS.include?(play)
          raw = Mechanics.fetch_param(params, :cards) || "self"
          cards = raw == "self" ? :self : CardSpec.build(raw, errors, "#{path}.cards")
          # CR 400.11c: a card outside the game has no abilities that work there; a permanent brings cards in.
          errors << "#{path}.zones: \"outside\" needs a card spec in `cards`" if cards == :self && zones.include?("outside")
          once = Mechanics.flag_param(params, :once_each_turn, errors, path)
          extra = Mechanics.fetch_param(params, :enters_with)
          extra &&= EntersWithCounters.read_counters(extra, errors, "#{path}.enters_with")
          new(zones, cards, play, once, extra)
        end

        # `zone: "graveyard"` or `zones: ["outside", "graveyard"]`, one of the two.
        def self.zones_param(params, errors, path)
          one = Mechanics.fetch_param(params, :zone)
          many = Mechanics.fetch_param(params, :zones)
          if many.nil?
            errors << "#{path}.zone: must be one of #{ZONES.join(", ")}" unless ZONES.include?(one)
            return [one]
          end
          errors << "#{path}: give `zone` or `zones`, not both" if one
          return many.uniq if many.is_a?(Array) && !many.empty? && many.all? { ZONES.include?(it) }

          errors << "#{path}.zones: must be a non-empty list of #{ZONES.join(", ")}"
          []
        end

        def initialize(zones, cards, play, once, enters_with)
          super()
          @zones = zones.freeze
          @cards = cards
          @play = play
          @once = once
          @enters_with = enters_with&.freeze
          freeze
        end

        def self? = @cards == :self
        def kind = :play_from
        def mana_ability? = false
        def allowed_types = nil
        def try_effects = []

        def outside? = zones.include?("outside")

        # Whether the card is in a zone this permission names. A card outside the game is a detached object
        # in the pseudo-zone :outside (Engine::Permissions#outside_object; outside the game isn't a zone).
        def holds?(engine, obj)
          zones.any? do |zone|
            next obj.zone == :library && engine.player(obj.owner).library.first == obj.id if zone == "library_top"

            obj.zone.to_s == zone
          end
        end

        WHERE = { "library_top" => "the top of your library", "outside" => "outside the game" }.freeze

        def to_s
          what = self? ? "this card" : "#{cards}s"
          where = zones.map { WHERE.fetch(it) { |zone| "your #{zone}" } }.join(" or from ")
          text = "#{"Once during each of your turns, " if once}you may #{play} #{what} from #{where}"
          enters_with ? "#{text}; it enters with #{enters_with.map { |k, n| "#{n} #{k}" }.join(", ")} counter(s)" : text
        end
      end

      # Looking at the top card of your library at any time (CR 401.5).
      class LookAtTop < Primitive
        primitive :ability, :look_at_top,
                  description: "While this permanent is on the battlefield, its controller sees the top card of " \
                               "their library (the `library_top` of their view).",
                  rules: %w[401.5 604.1], example: "look_at_top"

        INSTANCE = new.freeze

        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, [], errors, path)
          INSTANCE
        end

        def kind = :look_at_top
        def mana_ability? = false
        def allowed_types = nil
        def try_effects = []
        def to_s = "Its controller sees the top card of their library (CR 401.5)"
      end
    end

    module Effects
      # (exile_top, exiling the top N cards: see effects/library.rb.)

      # Exiling cards from the top of a library one at a time until a nonland card is exiled (CR 701.13).
      class ExileUntil < Effect
        UNTIL = %w[nonland].freeze

        primitive :effect, :exile_until,
                  description: "Each referenced player exiles cards from the top of their library until they exile a " \
                               "card matching `until` (or the library is empty). All exiled cards are the result.",
                  rules: %w[406.1 701.13a 400.7j], params: { "until" => UNTIL.join(" | "), "to" => "selector" },
                  example: { "exile_until" => { "until" => "nonland", "to" => { "target" => 0 } } }

        def self.keys = %w[until to if]
        def self.default_to = "you"

        def setup(params, errors, path)
          @until = Mechanics.fetch_param(params, :until)
          errors << "#{path}.until: must be one of #{UNTIL.join(", ")}" unless UNTIL.include?(@until)
        end

        def to_s = "exile from the top until a #{@until} card → #{to}"

        def apply(engine, ctx)
          players(engine, ctx).each do |index|
            library = engine.player(index).library
            until library.empty?
              exiled = engine.move!(library.first, :exile, reason: "exile")
              break if exiled.nil? || !engine.chars(exiled).land?
            end
          end
        end
      end

      # Permission to play exiled cards for a duration (CR 611.2, 601.3; see Engine::Permissions). With
      # `choose`, the controller first chooses one matching card per owner among them. `zone: "graveyard"`: the
      # referenced cards in a graveyard instead ("mill a card. You may play that card this turn"); the permission
      # ends once the card leaves it (a new object, CR 400.7).
      #
      # Who may play them and how (riders):
      #   `to_player`      "controller" (default), "owner" (each card's owner, CR 108.3) or a player selector
      #   `cost_increase`  generic mana added to the total cost of a spell cast with this permission (601.2f)
      #   `any_mana_type`  mana of any type may be spent to cast it (CR 609.4b)
      #   `during`         "your_turn": only during the permission's player's turn
      #   `waterbend`      "mana_value": cast by waterbending {X} rather than paying its mana cost, X its mana
      #                    value (an alternative cost, CR 118.9, 701.67a)
      # Riders like these are stored on the permission (`state.effects` entry) and copied into the play
      # method, so only casts that use this permission (`via: "effect:<timestamp>"`) see them. A
      # `while_you_control_source` permission ends when its source leaves or changes control (CR 611.2b).
      class PlayPermission < ChoiceEffect
        DURATIONS = %w[end_of_turn end_of_your_next_turn until_your_next_end_step while_exiled
                       while_you_control_source].freeze
        PLAYERS = %w[controller owner].freeze
        ZONES = %w[exile graveyard].freeze

        primitive :effect, :play_permission,
                  description: "A player may play (`play: \"play\"`, default) or cast (`\"cast\"`) each referenced " \
                               "exiled card (`zone: \"graveyard\"`: card in a graveyard) matching `for`/`not_types`, " \
                               "paying its costs and following timing rules (a land uses a land play), " \
                               "for `duration`: end_of_turn (default), end_of_your_next_turn, until_your_next_end_step, " \
                               "while_exiled or while_you_control_source (\"for as long as you control this creature\"). " \
                               "With " \
                               "`choose: \"one_per_owner\"` only one chosen card per owner. `to_player`: who may " \
                               "play it, \"controller\" (default, the effect's controller), \"owner\" (the card's " \
                               "owner) or a player selector (a face-down card: only someone who may look at it). " \
                               "`cost_increase`: spells cast this way cost that much generic mana more. " \
                               "`any_mana_type: true`: mana of any type can be spent to cast those spells. " \
                               "`during: \"your_turn\"`: only during your turn. `waterbend: \"mana_value\"`: cast it by " \
                               "waterbending {X} rather than paying its mana cost, where X is its mana value.",
                  rules: %w[611.2a 611.2b 601.3 305.1 305.2 400.7 514.2 601.2f 108.3 406.3b 609.4b 118.9 701.67a],
                  params: { "to" => "selector (usually {\"result\": n})", "duration" => DURATIONS.join(" | "),
                            "play" => "play | cast", "for" => "card spec", "not_types" => "list of card types",
                            "choose" => "one_per_owner", "to_player" => "controller | owner | player selector",
                            "cost_increase" => "integer >= 1", "any_mana_type" => "boolean",
                            "exile_instead" => "true or a card spec: if a spell cast this way (matching it) would be put " \
                                               "into a graveyard, it's exiled instead (CR 614.1a)",
                            "during" => "your_turn", "waterbend" => "mana_value",
                            "zone" => "exile (default) | graveyard: where the referenced cards are" },
                  example: { "play_permission" => { "to" => { "result" => 0 }, "duration" => "end_of_your_next_turn" } }

        def self.keys
          %w[to duration play for not_types choose to_player cost_increase any_mana_type exile_instead during
             waterbend zone if]
        end

        def setup(params, errors, path)
          @duration = Mechanics.fetch_param(params, :duration) || "end_of_turn"
          durations = DURATIONS
          errors << "#{path}.duration: must be one of #{durations.join(", ")}" unless durations.include?(@duration)
          @play = Mechanics.fetch_param(params, :play) || "play"
          errors << "#{path}.play: must be play or cast" unless %w[play cast].include?(@play)
          @choose = Mechanics.fetch_param(params, :choose)
          errors << "#{path}.choose: must be one_per_owner" unless [nil, "one_per_owner"].include?(@choose)
          @filter = CardFilter.build(params, errors, path)
          @to_player = player_param(Mechanics.fetch_param(params, :to_player) || "controller", errors, path)
          @riders = riders(params, errors, path)
          @zone = zone_param(params, errors, path)
          @riders["zone"] = @zone if @zone == "graveyard"
        end

        def to_s
          who = { "controller" => "you", "owner" => "its owner" }.fetch(@to_player) { @to_player.to_s }
          more = @riders["cost_increase"] ? ", costs {#{@riders["cost_increase"]}} more" : ""
          more += ", mana of any type" if @riders["any_mana_type"]
          more += ", #{ExileInstead.words(@riders["exile_instead"])}" if @riders["exile_instead"]
          more += ", during your turn" if @riders["during"]
          more += ", by waterbending {X} (X: its mana value)" if @riders["waterbend"]
          where = @zone == "graveyard" ? " in a graveyard" : ""
          "#{who} may #{@play} #{@filter}#{where} (#{@duration.tr("_", " ")}#{more}) → #{to}"
        end

        def run(engine, ctx, locals)
          return :done unless locals["cards"] || condition.nil? || condition.true?(engine, ctx)
          # CR 611.2b: "for as long as you control [this]" that has already ended never starts.
          return :done unless engine.source_duration_holds?(@duration, ctx.source, ctx.controller)

          cards = (locals["cards"] ||= refs(engine, ctx).select { card_match?(engine, it) })
          picks = @choose ? choose(engine, ctx, locals, cards) : cards
          return :wait if picks == :wait

          source = ctx.source if Engine::Rules::WHILE_SOURCE.include?(@duration)
          picks.flat_map { |id| players_for(engine, ctx, id).map { [it, id] } }.group_by(&:first).each do |index, pairs|
            engine.grant_play_permission!(index, pairs.map(&:last), duration: @duration, play: @play, source: source, **@riders)
          end
          :done
        end

        private

        # CR 400.7: a card in a graveyard keeps its permission only while it stays there ("while_exiled" is exile's).
        def zone_param(params, errors, path)
          zone = Mechanics.fetch_param(params, :zone) || "exile"
          return zone if ZONES.include?(zone) && !(zone == "graveyard" && @duration == "while_exiled")

          errors << if ZONES.include?(zone) then "#{path}.duration: while_exiled needs zone exile"
                    else "#{path}.zone: must be one of #{ZONES.join(", ")}"
                    end
          "exile"
        end

        def player_param(raw, errors, path)
          return raw if PLAYERS.include?(raw)

          Selector.build(raw, errors, "#{path}.to_player", targets_count: @targets_count, results_count: @results_count)
        end

        def riders(params, errors, path)
          increase = Mechanics.fetch_param(params, :cost_increase)
          ok = increase.nil? || (increase.is_a?(Integer) && increase.positive?)
          errors << "#{path}.cost_increase: must be an integer >= 1" unless ok
          any_type = Mechanics.flag_param(params, :any_mana_type, errors, path)
          { "cost_increase" => increase, "any_mana_type" => (true if any_type),
            "exile_instead" => ExileInstead.build(params, errors, path),
            "during" => fixed_word(params, :during, "your_turn", errors, path),
            "waterbend" => fixed_word(params, :waterbend, "mana_value", errors, path) }.compact
        end

        def fixed_word(params, key, word, errors, path)
          value = Mechanics.fetch_param(params, key)
          errors << "#{path}.#{key}: must be \"#{word}\"" unless value.nil? || value == word
          value
        end

        # The players who may play `id`: the effect's controller, the card's owner, or the selected players.
        def players_for(engine, ctx, id)
          case @to_player
          when "controller" then [ctx.controller]
          when "owner" then [engine.object(id).owner]
          else @to_player.resolve(engine, ctx).filter_map { Filters.player_index(engine, it) }.uniq
          end
        end

        # A face-down card is judged face up (the permission is to play it face up, CR 406.3a).
        def card_match?(engine, id)
          obj = engine.state.objects[id]
          obj && obj.zone.to_s == @zone && engine.face_up(id) { @filter.match?(engine, obj) }
        end

        # One card per owner, in seat order; asked only when there's a choice.
        def choose(engine, ctx, locals, cards)
          asked = 0
          cards.group_by { engine.object(it).owner }.sort.map do |_owner, group|
            next group.first if group.size == 1

            answer = answers(locals)[asked]
            asked += 1
            next answer["object"] if answer

            return ask(engine, locals, ctx.controller, "Choose a card (#{@filter}) you may play",
                       group.map { { "type" => "choose", "object" => it } })
          end
        end
      end

      # Optional casting without paying mana costs during resolution (CR 608.2g, 118.9, 601.2a):
      # the controller picks a card, casts it right away (a cast frame on top of the resolving one; nobody
      # gets priority), then the resolution goes on. `count: "any"` repeats until they stop.
      class CastFree < ChoiceEffect
        FROM = %w[hand graveyard].freeze

        primitive :effect, :cast_free,
                  description: "The controller may cast referenced cards without paying their mana costs while this " \
                               "resolves. `to` names the cards ({\"result\": n}), or a player for the cards in their " \
                               "hand (default: your hand), or in the zone `from` (hand | graveyard). Only cards " \
                               "matching `for`/`not_types` with mana value up to `max_mana_value` (optional amount) " \
                               "that could be cast now (legal targets). `count`: 1 (default), up to N (an integer), or " \
                               "\"any\" (any number, one at a time). X is 0 (CR 107.3b). `play: true` " \
                               "(\"you may play\"): a land among them may be played, on your turn with a land play " \
                               "left (`{type: \"play_land\"}`). A face-down card is judged face up.",
                  rules: %w[608.2g 118.9 601.2a 107.3b 118.6a 305.2a 305.3 406.3a],
                  params: { "to" => "selector", "for" => "card spec", "not_types" => "list of card types",
                            "max_mana_value" => "amount", "count" => "integer >= 1 (default 1) or \"any\"",
                            "from" => FROM.join(" | "), "play" => "boolean",
                            "exile_instead" => "true or a card spec: if a spell cast this way (matching it) would be put " \
                                               "into a graveyard, it's exiled instead (CR 614.1a)",
                            "any_mana_type" => "boolean: mana of any type can be spent to cast it (CR 609.4b)" },
                  example: { "cast_free" => { "to" => { "result" => 0 }, "max_mana_value" => 3, "count" => "any" } }

        def self.keys = %w[to from for not_types max_mana_value count play exile_instead any_mana_type if]
        def self.default_to = "you"

        def setup(params, errors, path)
          @filter = CardFilter.build(params, errors, path)
          any_type = Mechanics.flag_param(params, :any_mana_type, errors, path)
          @riders = { "exile_instead" => ExileInstead.build(params, errors, path), "any_mana_type" => (true if any_type) }.compact
          raw = Mechanics.fetch_param(params, :max_mana_value)
          @max = raw.nil? ? nil : Amount.build(raw, errors, "#{path}.max_mana_value", targets_count: @targets_count)
          @count = Mechanics.fetch_param(params, :count) || 1
          errors << "#{path}.count: must be an integer >= 1 or \"any\"" unless @count == "any" || (@count.is_a?(Integer) && @count >= 1)
          @from = Mechanics.fetch_param(params, :from) || "hand"
          errors << "#{path}.from: must be one of #{FROM.join(", ")}" unless FROM.include?(@from)
          @play = Mechanics.flag_param(params, :play, errors, path)
        end

        def to_s
          more = @riders["any_mana_type"] ? ", mana of any type" : ""
          more += ", #{ExileInstead.words(@riders["exile_instead"])}" if @riders["exile_instead"]
          how_many = { "any" => "any number of", 1 => "a" }.fetch(@count) { "up to #{@count}" }
          "you may cast #{how_many} #{@filter}#{" from #{@from}" unless @from == "hand"} free#{more} → #{to}"
        end

        def run(engine, ctx, locals)
          return :done unless locals["asked"] || condition.nil? || condition.true?(engine, ctx)

          index = ctx.controller
          return :wait if locals["playing"] && play_land!(engine, index, locals) == :wait

          settle_cast!(engine, locals)
          answer = answers(locals)[locals.fetch("seen", 0)]
          if answer
            locals["seen"] = locals.fetch("seen", 0) + 1
            return :done if answer["type"] == "done"
            return start_cast!(engine, index, answer["object"], locals) unless answer["type"] == "play_land"

            engine.object(answer["object"]).memory.delete("face_down") # turned face up to be played (CR 406.3a)
            locals["playing"] = answer["object"]
            return :wait if play_land!(engine, index, locals) == :wait
          end
          return :done if @count != "any" && locals["cast"].to_i >= @count

          choices = candidates(engine, ctx, locals)
          return :done if choices.empty?

          ask(engine, locals, index, prompt, choices + [{ "type" => "done" }])
        end

        # How the cards are cast (Engine::Permissions#play_method); Effects::Cast pays the costs instead.
        def via = "free"
        def prompt = "You may cast a spell without paying its mana cost"
        def castable_now?(engine, index, id) = engine.free_castable?(index, id)

        private

        # After the cast frame: the card left its zone (it was cast), or it's back (cancelled: declined).
        def settle_cast!(engine, locals)
          id = locals.delete("casting") or return
          engine.state.objects.key?(id) ? (locals["declined"] ||= []) << id : locals["cast"] = locals["cast"].to_i + 1
        end

        # `{"type" => "cast" | "play", "object" => id}` for each card that may be cast (or, with `play`, a land
        # played) now; a face-down card is judged face up (CR 406.3a).
        def candidates(engine, ctx, locals)
          limit = @max&.value(engine, ctx)
          index = ctx.controller
          cards(engine, ctx).filter_map do |id|
            next if locals.fetch("declined", []).include?(id)

            engine.face_up(id) do
              obj = engine.object(id)
              next unless @filter.match?(engine, obj) && (limit.nil? || engine.chars(obj).mana_cost&.mana_value.to_i <= limit)

              if engine.chars(obj).land? then { "type" => "play_land", "object" => id } if @play && land_play?(engine, index)
              elsif castable_now?(engine, index, id) then { "type" => "cast", "object" => id }
              end
            end
          end
        end

        def start_cast!(engine, index, id, locals)
          locals["casting"] = id
          engine.begin_cast!(index, id, via: via, riders: @riders)
          :wait
        end

        # CR 305.2a, 305.3: a land is played during resolution only on your turn, with a land play left.
        def land_play?(engine, index) = engine.state.active == index && engine.land_play_available?(index)

        # Plays the land (CR 305.1) after its "as this enters" choice (CR 614.12); it counts as a played card.
        def play_land!(engine, index, locals)
          id = locals["playing"]
          return :wait if engine.ask_entering_choices!(locals, [[id, index]]) == :wait

          locals.delete("playing")
          locals["cast"] = locals["cast"].to_i + 1
          engine.player(index).lands_played += 1
          engine.put_played_land!(index, id, enters: engine.with_entering_answer(locals, id, index, nil))
          :done
        end

        # Referenced cards still in the zone they were put in; a player stands for their hand (or graveyard).
        def cards(engine, ctx)
          refs(engine, ctx).flat_map do |ref|
            index = Filters.player_index(engine, ref)
            next engine.player(index).public_send(@from).dup if index
            next [] unless engine.state.objects.key?(ref)

            %i[stack battlefield].include?(engine.object(ref).zone) ? [] : [ref]
          end
        end
      end

      # Discover N (CR 701.57a): exile from the top until a nonland card with mana value N or less; cast it
      # without paying its mana cost or put it into your hand; the rest go on the bottom in a random order.
      class Discover < ChoiceEffect
        primitive :effect, :discover,
                  description: "Discover `amount`: exile cards from the top of your library until you exile a nonland " \
                               "card with mana value `amount` or less. You may cast it without paying its mana cost; " \
                               "if you don't, it goes into your hand. The other exiled cards go on the bottom of " \
                               "your library in a random order.",
                  rules: %w[701.57a 701.57b 701.57c 608.2g 118.9],
                  params: { "amount" => "amount" },
                  example: { "discover" => { "amount" => 5 } }

        def self.keys = %w[amount if]
        def self.default_to = "you"

        def run(engine, ctx, locals)
          return :done unless locals["exiled"] || condition.nil? || condition.true?(engine, ctx)

          index = ctx.controller
          exile_until_hit!(engine, ctx, locals) unless locals["exiled"]
          hit = locals["hit"]
          return :wait if hit && decide(engine, index, locals, hit) == :wait

          rest = locals["exiled"].select { engine.state.exile.include?(it) } # all but a card cast or kept
          engine.state.rng.shuffle!(rest)
          rest.each { engine.move!(it, :library, position: :bottom, reason: "discover") }
          :done
        end

        private

        # The greatest mana value a hit may have.
        def limit(engine, ctx) = amount_for(engine, ctx)

        # What happens to a hit that isn't cast: an option type, a prompt, and the move.
        def miss_type = "hand"
        def prompt = "Discover: cast it without paying its mana cost, or put it into your hand"
        def miss!(engine, hit) = engine.move!(hit, :hand, reason: "discover")

        def exile_until_hit!(engine, ctx, locals)
          n = limit(engine, ctx)
          library = engine.player(ctx.controller).library
          locals["exiled"] = []
          until library.empty?
            card = engine.move!(library.first, :exile, reason: "discover") or break
            locals["exiled"] << card.id
            c = engine.chars(card)
            next if c.land? || c.mana_cost&.mana_value.to_i > n

            locals["hit"] = card.id
            break
          end
        end

        # Cast it (a frame), or not (`miss!`); a cancelled cast counts as not casting it.
        def decide(engine, index, locals, hit)
          return if locals["decided"]

          if locals.key?("casting")
            locals.delete("casting")
          else
            answer = answers(locals).first
            unless answer
              choices = [{ "type" => miss_type, "object" => hit }]
              choices.unshift({ "type" => "cast", "object" => hit }) if engine.free_castable?(index, hit)
              return ask(engine, locals, index, prompt, choices)
            end
            if answer["type"] == "cast"
              locals["casting"] = hit
              engine.begin_cast!(index, hit, via: "free")
              return :wait
            end
          end
          locals["decided"] = true
          miss!(engine, hit) if engine.state.objects.key?(hit)
          nil
        end
      end
    end
  end
end
