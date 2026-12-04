# frozen_string_literal: true

require_relative "entering_choices"
require_relative "../copy_except"
require_relative "../follow_up"

module Enjine
  module Mechanics
    module Abilities
      # "You may have this creature enter as a copy of any artifact or creature on the battlefield" (CR 707.5,
      # 614.1c, 614.12): as it would enter, its controller chooses a permanent matching `of` (or none); it
      # enters as a copy of it, with the `except` modifications, and with `with_counters: true` also with
      # the same number and kinds of counters the copied permanent has. `of` may name cards in a graveyard
      # instead ("enter as a copy of any creature card in a graveyard", {"graveyard_card": ...}): the copy has
      # the card's copiable values (CR 707.2). `then`: effects right after it entered as a copy, usually a
      # reflexive_trigger ("When you do, exile that card", CR 603.12), reading {"triggering": "object"} (the
      # copied object) and "player" (its owner).
      class EnterAsCopy < EnteringChoice
        # Where the copied object may be.
        ZONES = %i[battlefield graveyard].freeze

        primitive :ability, :enter_as_copy,
                  description: "As this permanent enters, its controller may choose a permanent on the battlefield " \
                               "matching `of` (or, with a `graveyard_card` filter, a card in a graveyard); it enters " \
                               "as a copy of it (its copiable values, with the `except` modifications) and its enter " \
                               "abilities trigger. `with_counters: true`: it also enters with the counters the copied " \
                               "permanent has. `then`: effects once it entered as a copy, usually a reflexive_trigger " \
                               "(\"When you do, exile that card\"), reading {\"triggering\": \"object\"} (what it " \
                               "copied) and \"player\" (its owner). Choosing none: it enters as itself.",
                  rules: %w[707.5 707.2 707.9b 205.1a 614.1c 614.12 603.12],
                  params: { "of" => "filter (the permanents, or graveyard cards, it may copy)",
                            "except" => Mechanics::CopyExcept::PARAM, "with_counters" => "boolean",
                            "then" => "list of effects (a reflexive_trigger for \"When you do, ...\")" },
                  example: { "enter_as_copy" => { "of" => { "permanent" => { "any_of" => %w[artifact creature] } },
                                                  "except" => { "legendary" => false }, "with_counters" => true } }

        attr_reader :filter, :except, :with_counters, :follow_up

        def self.build(params, errors, path, **)
          Mechanics.check_keys(params, %w[of except with_counters then], errors, path)
          raw = Mechanics.fetch_param(params, :of)
          filter = raw.nil? ? (errors << "#{path}.of: required") && nil : Mechanics.build_entry(:filter, raw, errors, "#{path}.of")
          zones = filter ? zones(filter) : []
          errors << "#{path}.of: must name permanents or graveyard cards" unless (zones - ZONES).empty?
          except = Mechanics::CopyExcept.build(Mechanics.fetch_param(params, :except), errors, "#{path}.except")
          with_counters = Mechanics.flag_param(params, :with_counters, errors, path)
          errors << "#{path}.with_counters: a card in a graveyard has no counters" if with_counters && zones.include?(:graveyard)
          new(filter, except, with_counters, FollowUp.build(params, errors, path))
        end

        # The zones a filter's objects are in.
        def self.zones(filter)
          return filter.filters.flat_map { zones(it) }.uniq if filter.respond_to?(:filters)

          [(filter.respond_to?(:base) ? filter.base : filter).zone]
        end

        def initialize(filter, except, with_counters, follow_up = nil)
          super()
          @filter = filter
          @except = except
          @with_counters = with_counters
          @follow_up = follow_up
          freeze
        end

        def try_effects = [follow_up].compact

        def to_s
          what = filter.is_a?(Class) ? filter.primitive_name : filter
          what = "#{what} card in a graveyard" if filter.is_a?(Filters::Restricted) && filter.base == Filters::GraveyardCard
          "you may have it enter as a copy of a #{what}#{Mechanics::CopyExcept.to_s(except)}" \
            "#{" with its counters" if with_counters}#{"; then #{follow_up}" if follow_up}"
        end

        def options(engine, controller)
          candidates = filter ? filter.candidates_for(engine, controller, nil) : []
          candidates.select { ZONES.include?(engine.state.objects[it]&.zone) }.map { { type: "copy", object: it } } +
            [{ type: "dont_copy" }]
        end

        # What it enters with (Engine#enters_from_answer): the copy, the copied permanent's counters, and the
        # follow-up to run once it entered (Engine::Copies#copy_follow_up!).
        def enters_with(engine, answer)
          obj = answer[:type] == "copy" && engine.state.objects[answer[:object]]
          return nil unless obj && ZONES.include?(obj.zone)

          card, except = engine.copiable_values(obj)
          enters = { "copy" => { "card" => card, "except" => Engine::Copies.merge_except(except, @except) } }
          enters["copy_then"] = { "ref" => follow_up.ref, "facts" => { "object" => obj.id, "player" => obj.owner } } if follow_up
          with_counters && !obj.counters.empty? ? enters.merge("counters" => obj.counters.dup) : enters
        end

        def enters_for(_answer) = nil
      end
    end
  end
end
