# frozen_string_literal: true

module Enjine
  module Mechanics
    # The context an effect runs in.
    # `results` lists, per earlier effect of the same effect list, the objects that effect
    # moved or created (CR 400.7j: "the card exiled this way"); see Selector {"result": n}.
    # `amounts`: per earlier effect, how much it changed (life an earlier effect took); see Amount {"this_way": n}.
    # `memory`: stands in for the resolving ability's memory while a trigger condition is checked (CR 603.4).
    # `result_cards`: the card each result object was, for results that have since left their zone (Effects::Repeat).
    EffectContext = Struct.new(:controller, :source, :object, :targets, :results, :amounts, :memory, :result_cards)

    # Data form of "who/what does this effect apply to":
    #   {"target": 0}                               the first chosen target
    #   "self"                                      the source permanent, or the source card while it's still in
    #                                               the graveyard, hand or exile ("return this card from your
    #                                               graveyard", CR 113.6m; it's a new object once it moves, CR 400.7).
    #                                               In a leaves-the-battlefield trigger of the source itself ("when
    #                                               this dies, exile it"), the new object it became in the public zone
    #                                               it went to, while it's still there (CR 400.7e, 603.10a). Amounts
    #                                               read a source that has left as it last existed (Amount.refs).
    #   "you"                                       the controller
    #   "each_opponent"                             every opponent
    #   "attached"                                  what the source is attached to ("enchanted creature", CR 303.4m)
    #   {"each": "creature", "controller": "you"}  every matching object (you | opponent | any)
    #   {"each": "creature", "controller": {"target": 0}}  every matching object the targeted player controls ("each
    #                                               creature target player controls", CR 608.2b)
    #   {"result": 0}                               what effect 0 of this list moved or created (CR 400.7j)
    #   {"result": 0, "for": card spec}             only those that match ("if the exiled card is a land card")
    #   {"controller_of": selector}                 the controller of each referenced object ("its controller");
    #                                               one that has left the battlefield as it last existed (CR 608.2h)
    #   {"triggering": "object" | "player"}        what the trigger event was about ("that creature",
    #                                               "that player", CR 603.2); see Triggers.event_facts
    #   {"triggering": "objects"}                   a `batched` trigger's objects, one per occurrence in the batch
    #                                               ("those creatures", CR 603.2c)
    #   {"triggering": "targets"}                   the targets of the spell a cast trigger saw that matched its
    #                                               `targets` filter ("those creatures", CR 601.2c)
    #   {"triggering": "ability"}                   the activated or triggered ability on the stack the trigger
    #                                               event was about ("copy that ability", CR 707.10)
    #   "watched"                                   what a delayed triggered ability watches (CR 603.7c)
    #   "exiled_with"                               cards in exile exiled with the source (linked abilities, CR 607.2a)
    #   "exiled_for_cost"                           cards this spell or ability exiled to pay its cost, still in exile
    #                                               ("copy those exiled cards", CR 607.2a)
    #   "gift_recipient"                           the opponent chosen for the spell's gift (CR 702.174a)
    #   "granter"                                   the permanent whose static ability granted this ability ("Return
    #                                               Trusty Boomerang to its owner's hand", CR 607.1a), while it's still
    #                                               on the battlefield; the source itself for an ability it has printed
    class Selector
      CONTROLLERS = %w[you opponent any].freeze
      TRIGGERING = %w[object objects player targets ability].freeze
      # Where "self" finds its source (CR 113.6m); a source that changed zones is a new object (CR 400.7).
      SELF_ZONES = %i[battlefield graveyard exile hand].freeze
      # Where a leaves-the-battlefield trigger can still find the object its source became (CR 400.7e).
      PUBLIC_ZONES = %w[battlefield graveyard exile stack command].freeze

      attr_reader :kind, :value, :controller

      def self.build(data, errors, path, targets_count:, results_count: 0)
        case data
        when "self", "you", "each_opponent", "attached", "watched", "exiled_with", "exiled_for_cost", "gift_recipient", "granter"
          new(data.to_sym)
        when Hash
          data = data.transform_keys(&:to_s)
          return build_result(data, errors, path, results_count) if data.key?("result")
          return build_controller_of(data, errors, path, targets_count, results_count) if data.key?("controller_of")
          return build_triggering(data, errors, path) if data.key?("triggering")

          build_hash(data, errors, path, targets_count)
        else
          errors << "#{path}: must be {\"target\": n}, \"self\", \"you\", \"each_opponent\", \"attached\" or {\"each\": filter}"
          nil
        end
      end

      # {"result": n}: n must name an earlier effect of the same list (a nested list sees its parent's).
      def self.build_result(data, errors, path, results_count)
        Mechanics.check_keys(data, %w[result for], errors, path)
        index = data["result"]
        unless index.is_a?(Integer) && index >= 0 && index < results_count
          errors << "#{path}.result: must refer to one of the #{results_count} earlier effects"
        end
        new(:result, index, spec: data.key?("for") ? CardSpec.build(data["for"], errors, "#{path}.for") : nil)
      end

      def self.build_controller_of(data, errors, path, targets_count, results_count)
        Mechanics.check_keys(data, %w[controller_of], errors, path)
        inner = build(data["controller_of"], errors, "#{path}.controller_of", targets_count: targets_count,
                                                                              results_count: results_count)
        new(:controller_of, inner)
      end

      def self.build_triggering(data, errors, path)
        Mechanics.check_keys(data, %w[triggering], errors, path)
        errors << "#{path}.triggering: must be one of #{TRIGGERING.join(", ")}" unless TRIGGERING.include?(data["triggering"])
        new(:triggering, data["triggering"])
      end

      def self.build_hash(data, errors, path, targets_count)
        if data.key?("target")
          index = data["target"]
          unless index.is_a?(Integer) && index >= 0 && index < targets_count
            errors << "#{path}.target: must refer to one of the #{targets_count} declared targets"
          end
          Mechanics.check_keys(data, %w[target], errors, path)
          new(:target, index)
        elsif data.key?("each")
          build_each(data, errors, path, targets_count)
        else
          errors << "#{path}: needs \"target\" or \"each\""
          nil
        end
      end

      # `controller`: you | opponent | any, or {"target": n}, a targeted player ("each creature target player
      # controls").
      def self.build_each(data, errors, path, targets_count)
        Mechanics.check_keys(data, %w[each controller], errors, path)
        filter = Mechanics.build_entry(:filter, data["each"], errors, "#{path}.each")
        controller = data.fetch("controller", "any")
        if controller.is_a?(Hash) && controller.transform_keys(&:to_s).keys == ["target"]
          return new(:each, filter, build_hash(controller.transform_keys(&:to_s), errors, "#{path}.controller", targets_count))
        end

        errors << "#{path}.controller: must be one of #{CONTROLLERS.join(", ")} or {\"target\": n}" unless CONTROLLERS.include?(controller)
        new(:each, filter, controller)
      end

      def initialize(kind, value = nil, controller = nil, spec: nil)
        @kind = kind
        @value = value
        @controller = controller
        @spec = spec
        freeze
      end

      def to_s
        case kind
        when :target then "target ##{value + 1}"
        when :result then "the #{@spec ? "#{@spec}(s)" : "object(s)"} from effect ##{value + 1}"
        when :controller_of then "the controller of #{value}"
        when :self then "itself"
        when :attached then "the attached permanent"
        when :triggering then "the triggering #{value}"
        when :watched then "the watched object(s)"
        when :you then "you"
        when :each_opponent then "each opponent"
        when :exiled_with then "the cards exiled with it"
        when :exiled_for_cost then "the cards exiled to pay its cost"
        when :gift_recipient then "the chosen opponent"
        when :granter then "the permanent granting it"
        when :each then "each #{value.primitive_name.tr("_", " ")}#{controlled_by_text}"
        end
      end

      # Resolves to a list of references (object ids / "player:<name>") at resolution time. `follow: false`: "self"
      # never names the new object a source that left the battlefield became (an amount reads it as it last
      # existed instead, CR 608.2h).
      def resolve(engine, ctx, follow: true)
        case kind
        when :target then Array(ctx.targets[value]).compact # a counted target's slot holds a list (CR 601.2c)
        when :result then results(engine, ctx)
        when :self then own(engine, ctx, follow)
        when :attached then attached(engine, ctx)
        when :triggering then triggering(engine, ctx)
        when :watched, :gift_recipient then remembered(engine, ctx)
        when :you then [Filters.player_ref(engine, ctx.controller)]
        when :each_opponent
          engine.state.players.each_index.reject { it == ctx.controller }.map { Filters.player_ref(engine, it) }
        when :each then each(engine, ctx)
        when :controller_of then controllers(engine, ctx)
        when :exiled_with, :exiled_for_cost then Linked.exiled(engine, kind, ctx)
        when :granter then granter(engine, ctx)
        end
      end

      # What the resolving triggered ability remembers (the event facts, watched objects).
      def self.memory(engine, ctx) = ctx.memory || engine.find_object(ctx.object)&.memory || {}

      # What a delayed trigger watches; the opponent chosen for a gift, kept by the spell or the permanent it
      # became (CR 702.174b).
      def remembered(engine, ctx)
        return Array(Selector.memory(engine, ctx)["watched"]) if kind == :watched

        Array(Selector.memory(engine, ctx)["gift"] || engine.state.objects[ctx.source]&.memory&.[]("gift"))
      end

      private

      # CR 400.7e: an ability that triggered on its source leaving the battlefield can find the new object it became
      # in the public zone it moved to ("source_moved_to", Engine::Triggering#queue_trigger), if it's still there.
      def own(engine, ctx, follow)
        return [ctx.source] if SELF_ZONES.include?(engine.state.objects[ctx.source]&.zone)
        return [] unless follow

        moved = Selector.memory(engine, ctx)["source_moved_to"]
        obj = moved && engine.state.objects[moved]
        obj && PUBLIC_ZONES.include?(obj.zone.to_s) && !obj.memory["face_down"] ? [moved] : []
      end

      def results(engine, ctx)
        found = Array(ctx.results&.[](value))
        @spec ? found.select { result_matches?(engine, ctx, it) } : found
      end

      # A result still in its zone is matched as it is now; one that has since moved (a new object, CR 400.7) as
      # the card it was when the effect moved it, if the context remembers it (CR 608.2h: "if it's a land card"
      # after "return it to the battlefield").
      def result_matches?(engine, ctx, id)
        obj = engine.state.objects[id]
        return @spec.match?(engine, obj, ctx) if obj

        card = ctx.result_cards&.[](id) or return false
        @spec.chars_match?(engine, engine.catalog.fetch(card).printed_characteristics, ctx)
      end

      def controllers(engine, ctx)
        Array(value&.resolve(engine, ctx, follow: false)).filter_map do |ref|
          obj = engine.state.objects[ref]
          controller = if obj && %i[battlefield
                                    stack].include?(obj.zone)
                         obj.controller
                       else
                         engine.resolving_last_known(ref)&.fetch("controller") ||
                           engine.find_object(ctx.object)&.memory&.dig(Linked::LKI, ref) || obj&.controller
                       end
          controller && Filters.player_ref(engine, controller)
        end.uniq
      end

      def granter(engine, ctx)
        id = engine.find_object(ctx.object)&.memory&.[]("granter") || ctx.source
        engine.state.battlefield.include?(id) ? [id] : []
      end

      def triggering(engine, ctx)
        found = Selector.memory(engine, ctx).fetch("triggering", {})[value]
        return [] if found.nil?

        case value
        when "player" then [Filters.player_ref(engine, found)]
        when "ability" then [engine.stack_object_for(found)].compact
        else Array(found)
        end
      end

      # CR 301.5f / 303.4m: "equipped/enchanted creature" is whatever the source is attached to now.
      def attached(engine, ctx)
        to = engine.state.objects[ctx.source]&.attached_to
        to && engine.state.battlefield.include?(to) ? [to] : []
      end

      def controlled_by_text
        return " #{controller} controls" if controller.is_a?(Selector)

        { "you" => " you control", "opponent" => " an opponent controls" }[controller]
      end

      # With a target player as the controller, what that player controls; nothing once it's an illegal target
      # (CR 608.2b).
      def each(engine, ctx)
        players = controller.resolve(engine, ctx).filter_map { Filters.player_index(engine, it) } if controller.is_a?(Selector)
        value.candidates_for(engine, ctx.controller, ctx.source, ctx: ctx).select do |ref|
          index = Filters.player_index(engine, ref)
          owner = index || engine.object(ref).controller
          next players.include?(owner) if players

          controller == "any" || (controller == "you") == (owner == ctx.controller)
        end
      end
    end
  end
end
