# frozen_string_literal: true

module Enjine
  # A state change about to happen (CR 614.1). Mutations are proposed first, passed
  # through replacement effects, then executed, so "enters tapped", "if it would die,
  # exile it instead" and damage prevention can modify them before they occur.
  #
  # kind: "zone_change" | "damage" | "life" | "draw" | "draw_cards" | "counters" | "untap" | "create_token"
  # data: plain Hash describing the change; a replacement that stops the change entirely
  #       ("instead remove a stun counter") sets data["cancelled"] = true
  # applied: ids of replacement effects already applied (each applies once, CR 614.5)
  Proposal = Struct.new(:kind, :data, :applied)

  # The replacement-effect pass (CR 614-616).
  #
  # Applies, in order: the entering permanent's own self-replacement effects and the rules' own
  # entering modifications from card types (e.g. a planeswalker enters with loyalty counters,
  # CR 306.5b, 616.1a), entering replacements of permanents already on the battlefield (extra
  # counters on permanents entering under their controller's control, CR 614.1c, 614.12), and the
  # effects of counters on the affected permanent (stun and shield counters, CR 122.1c-d).
  #
  # CR 616.1 lets the affected player (or the affected object's controller) choose the order when
  # several effects apply. The engine applies them in the order that player would always choose:
  # effects that let a permanent stay ("instead remove all +1/+1 counters", a shield counter) before
  # effects that send it elsewhere ("exile it instead"), "+1 counter" bonuses before doubling, and
  # "enters untapped" after every "enters tapped". No pair of these has two orders that each benefit
  # that player, so no decision is asked. Damage is where orders matter: the affected player chooses
  # one before the damage is dealt (Mechanics::DamageEvents, a damage_order decision).
  module Replacements
    module_function

    def apply(engine, proposal)
      engine.cast_replacements!(proposal) if proposal.kind == "zone_change" # beam me up, cast riders (Permissions)
      case proposal.kind
      when "zone_change" then zone_change!(engine, proposal)
      when "counters" then putting_counters!(engine, proposal)
      when "draw" then drawing!(engine, proposal)
      when "draw_cards" then drawing_cards!(engine, proposal)
      when "damage" then Mechanics::DamageEvents.replace!(engine, proposal) # abilities/damage_replacements.rb
      when "create_token" then creating_token!(engine, proposal)
      when "life" then gaining_life!(engine, proposal)
      end
      Mechanics::Counters.replace!(engine, proposal) unless proposal.data["cancelled"]
      dying!(engine, proposal) if proposal.kind == "zone_change" && !proposal.data["cancelled"]
      proposal
    end

    def zone_change!(engine, proposal)
      return entering!(engine, proposal) if proposal.data["to"] == :battlefield

      destroying!(engine, proposal)
    end

    # The first applicable ability of a battlefield permanent controlled by `player` that responds to
    # `hook` (and passes the block, if given) and hasn't modified this event yet (CR 614.5). It is marked as applied.
    def next_controlled(engine, proposal, hook, player)
      found = battlefield_abilities(engine, hook).find do |source, ability|
        source.controller == player && !proposal.applied.include?("#{source.id}:#{hook}") &&
          (!block_given? || yield(source, ability))
      end
      proposal.applied << "#{found[0].id}:#{hook}" if found
      found
    end

    # "If you would draw a card, draw two cards instead" (CR 614.11). Only one applies to this event;
    # the others apply to each of the draws it becomes (Engine#draw!).
    def drawing!(engine, proposal)
      player = proposal.data["player"]
      _, ability = next_controlled(engine, proposal, :replace_draw, player) do |source, found|
        found.amount && found.applies?(engine, player, source)
      end
      proposal.data["count"] = ability.amount if ability
    end

    # "If you would draw one or more cards, you draw that many cards plus one instead" (CR 614.11, 121.2): an
    # instruction to draw several cards is one event for it, so each such effect applies once (CR 614.5), its
    # condition checked before any card is drawn. Applied before the per-card "draw two instead" effects
    # (Engine#draw_cards!), the order the drawing player would choose (CR 616.1), as with life and counters.
    def drawing_cards!(engine, proposal)
      data = proposal.data
      battlefield_abilities(engine, :replace_draw).each do |source, ability|
        next unless ability.plus && ability.applies?(engine, data["player"], source)

        data["count"] += ability.extra(engine, source)
      end
    end

    # "If you would gain life, you gain twice that much / that much plus 1 instead" and "if an opponent would gain
    # life, that player loses that much life instead" (CR 614.1a, 119.10). Each applies once (CR 614.5), in the
    # order the affected player would always choose (CR 616.1): losing instead first (then nothing else applies,
    # it's no longer a life gain), then adding, then multiplying.
    def gaining_life!(engine, proposal)
      data = proposal.data
      return unless data["delta"].positive?

      found = battlefield_abilities(engine, :replaces_gain?).select { |source, ability| ability.replaces_gain?(data["player"], source) }
      loser = found.find { |_, ability| ability.lose? }
      return data["delta"] = -data["delta"] if loser

      doubling, adding = found.partition { |_, ability| ability.multiply }
      (adding + doubling).each { |source, ability| data["delta"] = ability.gained(engine, data["delta"], source) }
    end

    # "If one or more tokens would be created under your control, that many [tokens] are created
    # instead" (CR 614.1a, 111.1).
    def creating_token!(engine, proposal)
      _, ability = next_controlled(engine, proposal, :token_definition, proposal.data["player"])
      proposal.data["token"] = ability.token_definition.id if ability
      proposal.data["count"] *= 2 while next_controlled(engine, proposal, :doubles_tokens, proposal.data["player"]) # "twice that many"
    end

    # CR 701.8a, 704.5g-h: destroying a permanent, by an effect or for lethal damage / deathtouch.
    DESTROY_REASONS = %w[destroy sba_lethal_damage sba_deathtouch].freeze

    # "If [a permanent] would be destroyed, instead ..." (CR 614.8-style destruction replacements).
    def destroying!(engine, proposal)
      return unless DESTROY_REASONS.include?(proposal.data["reason"])

      obj = engine.object(proposal.data["object"]) # destroyed: on the battlefield (CR 701.8a)
      battlefield_abilities(engine, :replace_destroy).each do |source, ability|
        next if proposal.applied.include?("#{source.id}:replace_destroy") || !ability.replaces?(engine, obj, source)

        proposal.applied << "#{source.id}:replace_destroy"
        proposal.data["cancelled"] = true
        return ability.replace_destroy(engine, obj)
      end
    end

    # "If it would die this turn, exile it instead" and "If a creature an opponent controls would die, exile it
    # instead" (CR 614.1a, 700.4).
    def dying!(engine, proposal)
      data = proposal.data
      return unless data["to"] == :graveyard && engine.state.battlefield.include?(data["object"])

      obj = engine.object(data["object"])
      this_turn = engine.state.effects.any? { it["kind"] == "exile_if_dies" && it["affected"].include?(obj.id) }
      static = battlefield_abilities(engine, :exiles_dying?).find { |source, ability| ability.exiles_dying?(engine, obj, source) }
      data["to"] = :exile if this_turn || static
      # The one replacement that applies (CR 614.5) is the static's when there is one: its follow-up and link.
      (data["follow_ups"] ||= []) << static[1].follow_up_entry(static[0], obj) if static
    end

    # Bonus counters from "until end of turn, ... that many plus one of each of those kinds" effects of
    # the permanent's controller (CR 614.1a).
    def counter_bonus(engine, controller)
      engine.state.effects.sum { it["kind"] == "counter_bonus" && it["controller"] == controller ? it["amount"] : 0 }
    end

    # [[source permanent, ability]] for abilities of permanents on the battlefield that respond to `hook`.
    def battlefield_abilities(engine, hook)
      engine.state.battlefield.flat_map do |id|
        source = engine.object(id)
        engine.chars(source).abilities.filter_map { [source, it.ability] if it.ability.respond_to?(hook) }
      end
    end

    # "Put twice that many counters instead" (CR 614.1a) on counters put on a permanent.
    def putting_counters!(engine, proposal)
      obj = engine.object(proposal.data["object"])
      facts = Mechanics::Filters::Facts.new(chars: engine.chars(obj), counters: obj.counters,
                                            token: engine.token?(obj))
      proposal.data["amount"] += counter_bonus(engine, obj.controller) # "that many plus one" first (CR 616.1)
      battlefield_abilities(engine, :doubles?).each do |source, ability|
        next unless ability.doubles?(source, proposal.data["player"], obj.controller, proposal.data["counter"], facts)

        proposal.data["amount"] *= 2
      end
    end

    # CR 614.12-style status the permanent enters with.
    def entering!(engine, proposal)
      obj = engine.object(proposal.data["object"])
      enters = proposal.data["enters"]
      # Self-replacement effects of the entering permanent (CR 614.12: as it would exist on the battlefield,
      # with the face it enters with up, CR 712.9).
      face = engine.entering_face(obj, enters)
      (face || engine.definition(obj)).ability_instances.each do |inst|
        inst.ability.modify_entering(enters) if inst.ability.respond_to?(:modify_entering)
        if inst.ability.respond_to?(:modify_entering_for) # a condition checked for its controller (CR 614.1c)
          inst.ability.modify_entering_for(engine, proposal.data["controller"] || obj.owner, obj.id, enters)
        end
      end
      (face ? face.types : engine.chars(obj).types).each do |type|
        mod = Enjine.registry.fetch(:type, type)
        mod.entering(face || engine.definition(obj), enters) if mod.respond_to?(:entering)
      end
      others_entering!(engine, obj, proposal)
    end

    # Entering replacements of permanents already on the battlefield (CR 614.1c, 614.12).
    def others_entering!(engine, obj, proposal)
      controller = proposal.data["controller"] || obj.owner
      facts = Mechanics::Filters::Facts.new(chars: engine.chars(obj), counters: {}, token: engine.token?(obj))
      enters = proposal.data["enters"]
      battlefield_abilities(engine, :modify_other_entering).each do |source, ability|
        ability.modify_other_entering(enters) if source.id != obj.id && ability.affects_entering?(source, controller, facts)
      end
      # Counters it enters with are put on it by its controller (CR 122.6, 122.6a).
      bonus = counter_bonus(engine, controller)
      enters["counters"].transform_values! { it + bonus } if bonus.positive?
      battlefield_abilities(engine, :doubles?).each do |source, ability|
        enters["counters"].each_key do |kind|
          enters["counters"][kind] *= 2 if ability.doubles?(source, controller, controller, kind, facts)
        end
      end
      engine.chars(obj).subtypes.each do |sub| # e.g. a Saga enters with a lore counter (CR 715.3a)
        mod = Enjine.registry.fetch(:subtype, sub)
        mod.entering(engine.definition(obj), proposal.data["enters"]) if mod.respond_to?(:entering)
        mod.entering_for(engine, controller, enters) if mod.respond_to?(:entering_for) # a Siege's protector (CR 310.12)
      end
      entering_status!(engine, obj, controller, facts, enters)
    end

    # "Lands you control enter untapped" overrides every "enters tapped" (applied last, CR 616.1), and
    # "would enter while you control an attacking creature: instead it enters tapped and attacking".
    def entering_status!(engine, obj, controller, facts, enters)
      battlefield_abilities(engine, :enters_attacking?).each do |source, ability|
        next unless source.id != obj.id && ability.enters_attacking?(engine, source, controller, facts)

        enters["tapped"] = true
        enters["attacking"] = true
      end
      battlefield_abilities(engine, :enters_untapped?).each do |source, ability|
        enters["tapped"] = false if ability.enters_untapped?(source, controller, facts)
      end
    end
  end
end
