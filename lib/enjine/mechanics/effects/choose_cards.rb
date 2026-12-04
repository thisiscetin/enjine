# frozen_string_literal: true

module Enjine
  module Mechanics
    module Effects
      # Choose cards from among a set (CR 700.2-style choices made on resolution): from what an earlier
      # effect moved ({"result": n}), from a player's hand or graveyard, or from permanents. The chosen
      # cards go to `put`; `then` follows if a card was chosen ("if you do"), `otherwise` if none was
      # ("if you can't" / "if you don't").
      class ChooseCards < ChoiceEffect
        include NestedList

        PUT = %w[hand graveyard exile battlefield library_top library_bottom discard].freeze
        ZONES = %w[hand graveyard library].freeze
        REVEAL = %w[chosen all].freeze
        LISTS = %w[then otherwise].freeze

        primitive :effect, :choose_cards,
                  description: "You choose `count` (default 1; \"any\": any number; \"all\": every matching card, no " \
                               "choice) cards matching `for` from `from`: a " \
                               "selector (e.g. {\"result\": 0}, the cards an earlier effect milled) or a player's zone, " \
                               "{\"hand\": selector} / {\"graveyard\": selector} / {\"library\": selector}, or several of them " \
                               "(\"search its owner's graveyard, hand, and library\": one choice among them all). `optional`: you " \
                               "may choose fewer. Then " \
                               "they are put into `put` (`discard`: from a hand, its owner discards them; `tapped` onto the " \
                               "battlefield, under your control; exiled cards `link`ed to the source). `look`: you look at the " \
                               "whole zone first; `reveal`: \"chosen\" reveals what you chose, \"all\" the whole set. " \
                               "`then` runs if a card was chosen, `otherwise` if none was (\"if you can't\"). `random: true`: the " \
                               "cards are picked at random (the game's random number generator) instead of chosen. " \
                               "`chooser`: the player who chooses (a player selector, default \"you\"; e.g. " \
                               "\"each_opponent\" or {\"target\": 0}: \"target opponent chooses a card from among " \
                               "them\"); they look at the cards they choose from, and the cards still go where `put` " \
                               "says under your control. Its amount ({\"this_way\": n}) is how many of the cards came from a " \
                               "hand (\"draws a card for each card exiled from their hand this way\").",
                  rules: %w[701.20a 701.20e 400.7j 608.2c 607.2a 118.12 701.9a 701.9b 608.2d 701.23a 701.23b],
                  params: { "from" => "selector or {\"hand\"|\"graveyard\"|\"library\": player selector, ...}", "for" => "card spec",
                            "count" => "integer, \"any\" or \"all\"", "optional" => "boolean", "put" => PUT.join(" | "),
                            "tapped" => "boolean", "link" => "boolean", "look" => "boolean", "random" => "boolean",
                            "reveal" => REVEAL.join(" | "), "then" => "list of effects", "otherwise" => "list of effects",
                            "chooser" => "player selector (default \"you\")" },
                  example: { "choose_cards" => { "from" => { "result" => 0 }, "for" => { "permanent" => true },
                                                 "optional" => true, "put" => "hand" } }

        attr_reader :spec, :count, :put

        def self.keys = %w[from for count optional put tapped link look random reveal then otherwise chooser if]
        def self.default_to = "you"

        def setup(params, errors, path)
          @from_zones = parse_from(Mechanics.fetch_param(params, :from), errors, path)
          @from_zone = @from_zones.keys.first if @from_zones.size == 1
          @spec = CardSpec.build(Mechanics.fetch_param(params, :for), errors, "#{path}.for")
          @count = Mechanics.fetch_param(params, :count) || 1
          unless %w[any all].include?(@count) || (@count.is_a?(Integer) && @count.positive?)
            errors << "#{path}.count: must be a positive integer, \"any\" or \"all\""
          end
          @optional = Mechanics.flag_param(params, "optional", errors, path)
          @put = Mechanics.fetch_param(params, :put).to_s
          errors << "#{path}.put: must be one of #{PUT.join(", ")}" unless PUT.include?(@put)
          errors << "#{path}.put: discard takes cards from a hand" if @put == "discard" && @from_zone != "hand"
          @flags = %w[tapped link look random].to_h { [it, Mechanics.flag_param(params, it, errors, path)] }
          errors << "#{path}.count: must be a number to pick at random" if @flags["random"] && !@count.is_a?(Integer)
          @reveal = Mechanics.fetch_param(params, :reveal)
          errors << "#{path}.reveal: must be one of #{REVEAL.join(", ")}" unless @reveal.nil? || REVEAL.include?(@reveal)
          @lists = parse_lists(params, errors, path, LISTS)
          raw = Mechanics.fetch_param(params, :chooser)
          errors << "#{path}.chooser: random cards have no chooser" if raw && @flags["random"]
          @chooser = raw && Selector.build(raw, errors, "#{path}.chooser", targets_count: @targets_count,
                                                                           results_count: @results_count)
        end

        # {zone => player selector} for one or more players' zones (several are searched as one set, CR 701.23a), or
        # {nil => selector} for objects.
        def parse_from(raw, errors, path)
          return { nil => nil } if raw.nil? && (errors << "#{path}.from: required")
          return { nil => build_from(raw, errors, "#{path}.from") } unless raw.is_a?(Hash) && !raw.empty? &&
                                                                           raw.keys.all? { ZONES.include?(it.to_s) }

          raw.to_h { |zone, inner| [zone.to_s, build_from(inner, errors, "#{path}.from.#{zone}")] }
        end

        def build_from(raw, errors, path)
          Selector.build(raw, errors, path, targets_count: @targets_count, results_count: @results_count)
        end

        def nested_effects = @lists.values.flatten

        def to_s
          many = { "any" => "any number of", "all" => "all" }.fetch(count) { "#{"up to " if @optional}#{count}" }
          "choose #{many} #{spec}#{" at random" if @flags["random"]} from #{from_text} " \
            "→ #{put.tr("_", " ")}#{" (#{@chooser} chooses)" if @chooser}"
        end

        def from_text = @from_zones.map { |zone, from| "#{"the #{zone} of " if zone}#{from}" }.join(", ")

        # CR 118.3: as the optional part of a "may", the full number of cards must be available.
        def possible?(engine, ctx) = pool(engine, ctx).size >= (count.is_a?(Integer) ? count : 1)

        def run(engine, ctx, locals)
          return :done unless locals["asked"] || locals.key?("chose") || condition.nil? || condition.true?(engine, ctx)

          unless locals.key?("chose")
            show!(engine, ctx, locals)
            chosen = picked(engine, ctx, locals)
            choices = @flags["random"] || count == "all" || stop?(locals, chosen) ? [] : choices(engine, ctx, chosen)
            return ask(engine, locals, chooser(engine, ctx, locals), "Choose #{spec}", choices) unless choices.empty?

            return :wait if put == "battlefield" && engine.ask_entering_choices!(locals, chosen.map { [it, ctx.controller] }) == :wait

            locals["chose"] = !perform!(engine, ctx, chosen, locals).empty?
            locals["next"] = 0
          end
          run_list(engine, ctx, locals, @lists[locals["chose"] ? "then" : "otherwise"])
        end

        private

        # Who chooses (CR 608.2d): `chooser`'s first player, resolved once; the controller without one (or when it
        # names no player any more).
        def chooser(engine, ctx, locals)
          return ctx.controller unless @chooser

          locals["chooser"] ||= @chooser.resolve(engine, ctx).filter_map { Filters.player_index(engine, it) }.first ||
                                ctx.controller
        end

        # The cards chosen so far, or picked at random once (as in CR 701.9b, through the game's RNG).
        def picked(engine, ctx, locals)
          return locals["picked"] ||= pool(engine, ctx) if count == "all" # "all cards with that name": no choice
          return answers(locals).select { it["type"] == "choose" }.map { it["object"] } unless @flags["random"]

          locals["picked"] ||= engine.state.rng.shuffle!(pool(engine, ctx)).first(count)
        end

        # The cards to choose from, in a stable order.
        def pool(engine, ctx)
          refs = set(engine, ctx)
          refs.select { (obj = engine.state.objects[it]) && spec.match?(engine, obj, ctx) }
        end

        def set(engine, ctx)
          @from_zones.flat_map do |zone, from|
            refs = Array(from&.resolve(engine, ctx))
            next refs.select { engine.state.objects.key?(it) } unless zone

            refs.filter_map { Filters.player_index(engine, it) }.flat_map { engine.player(it).public_send(zone) }
          end.uniq
        end

        # Looking at or revealing the whole set happens once, before the choice (CR 701.20a, 701.20e).
        def show!(engine, ctx, locals)
          return if locals["shown"]

          locals["shown"] = true
          ids = set(engine, ctx)
          if @reveal == "all"
            ids.group_by { engine.object(it).owner }.each_value { engine.reveal!(engine.object(it.first).owner, it) }
          elsif @flags["look"]
            ids.group_by { engine.object(it).owner }.each { |owner, list| engine.look_at!(ctx.controller, owner, list) }
          end
          look_for_chooser!(engine, ctx, locals)
        end

        # Another player choosing among cards they can't see (a hand, a library) looks at them first (CR 701.20e).
        def look_for_chooser!(engine, ctx, locals)
          index = chooser(engine, ctx, locals)
          return if index == ctx.controller || @reveal == "all"

          hidden = pool(engine, ctx).select { %i[hand library].include?(engine.object(it).zone) || engine.face_down?(engine.object(it)) }
          hidden.group_by { engine.object(it).owner }.each { |owner, list| engine.look_at!(index, owner, list) unless owner == index }
        end

        def stop?(locals, chosen)
          answers(locals).any? { it["type"] == "done" } || (count != "any" && chosen.size >= count)
        end

        def choices(engine, ctx, chosen)
          ids = pool(engine, ctx) - chosen
          options = ids.map { { "type" => "choose", "object" => it } }
          return options if options.empty?

          options << { "type" => "done" } if @optional || count == "any"
          options
        end

        def perform!(engine, ctx, chosen, locals)
          engine.reveal!(ctx.controller, chosen) if @reveal == "chosen"
          from_hand = chosen.count { engine.state.objects[it]&.zone == :hand }
          engine.record_amount!(from_hand) if from_hand.positive? # "for each card exiled from their hand this way"
          return enter!(engine, ctx, chosen, locals) if put == "battlefield"

          chosen.filter_map { move(engine, ctx, it) }
        end

        # CR 614.12a: their "as this enters" choices were made first; they enter at the same time.
        def enter!(engine, ctx, chosen, locals)
          enters = @flags["tapped"] ? { "tapped" => true } : nil
          engine.enter_battlefield!(locals, chosen.map { [it, ctx.controller, enters] }, reason: "put")
        end

        def move(engine, ctx, id)
          case put
          when "discard" then engine.move!(id, :graveyard, reason: "discard") # CR 701.9a: the owner discards it
          when "library_top", "library_bottom"
            engine.move!(id, :library, reason: "put", position: put == "library_top" ? :top : :bottom)
          else
            fresh = engine.move!(id, put.to_sym, reason: put == "graveyard" ? "put" : put)
            engine.link_exiled!(ctx.source, fresh.id) if fresh && @flags["link"]
            fresh
          end
        end
      end
    end
  end
end
