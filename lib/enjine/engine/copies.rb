# frozen_string_literal: true

module Enjine
  class Engine
    # Copying objects (CR 707).
    #
    # A copy takes the copiable values of the object it copies (CR 707.2): the values printed on its card,
    # as modified by other copy effects and their exceptions (CR 707.9b). Every copiable value comes from a
    # card definition plus a few exceptions, so a copy is kept as plain data on the GameObject:
    #
    #   obj.card                      the card whose printed values it has: the copied card while a copy
    #                                 effect applies (so its abilities, triggers and stack objects all
    #                                 resolve against that card's data)
    #   memory["own_card"]            the card the object really is, while a copy effect changed obj.card
    #   memory["copy_effects"]        copy effects on a permanent, in timestamp order (CR 613.7): each
    #                                 {"card", "except", "duration" ("permanent" | "end_of_turn" |
    #                                 "until_your_next_turn", with its "controller"), "timestamp"}
    #   memory["copy_except"]         the exceptions of an object created as a copy (a token copy, CR 707.9)
    #   memory["token"]               true for a token that is a copy of a card (CR 111.1, 608.3f)
    #   memory["copy"]                "spell" for a copy of a spell (CR 707.10), "card" for a copy of a card
    #                                 (CR 707.12); they cease to exist outside the stack (and battlefield)
    #
    # Exceptions (CR 707.9a-b) are {"legendary": false, "keywords": [...], "types": [...], "subtypes": [...],
    # "supertypes": [...], "name": ..., "power": n, "toughness": n, "colors": [...]}; they are part of the
    # copy's copiable values, so copying a copy keeps them (CR 707.2).
    module Copies
      # ---- reading -------------------------------------------------------------------------------

      # A face-down object is its hidden card (Engine::FaceDownPermanents).
      def own_card(obj) = obj.memory["face_down_card"] || obj.memory["own_card"] || obj.card

      # A token (CR 111.1): created as one, or a copy of a permanent spell that resolved (CR 608.3f).
      def token?(obj) = obj.memory["token"] == true || catalog.fetch(own_card(obj)).token?

      # The exceptions of the copy effect that applies (nil if none).
      def copy_exceptions(obj)
        effects = obj.memory["copy_effects"]
        effects && !effects.empty? ? effects.last["except"] : obj.memory["copy_except"]
      end

      # What a copy of `obj` gets: [card id, exceptions] (CR 707.2, 707.3).
      def copiable_values(obj) = [obj.card, copy_exceptions(obj) || {}]

      # 707.9b: exceptions of a later copy effect apply on top of those it copied. A list the later one sets
      # (`replace`, CR 205.1a) replaces the earlier list; otherwise the lists add up (CR 205.1b).
      def self.merge_except(old, new)
        old ||= {}
        merged = old.merge(new.except("keywords", "types", "subtypes", "supertypes", "replace"))
        setting = Array(new["replace"])
        %w[keywords types subtypes supertypes].each do |key|
          list = setting.include?(key) ? Array(new[key]) : Array(old[key]) | Array(new[key])
          merged[key] = list unless list.empty?
        end
        replace = Array(old["replace"]) | setting
        merged["replace"] = replace unless replace.empty?
        merged
      end

      # The characteristics with a copy effect's exceptions applied (CR 707.9a-b).
      def self.apply_exceptions(chars, except)
        attrs = {}
        attrs[:name] = except["name"] if except["name"]
        setting = Array(except["replace"]) # CR 205.1a: set, not added (CR 205.1b)
        attrs[:supertypes] = setting.include?("supertypes") ? sym(except["supertypes"]) : chars.supertypes | sym(except["supertypes"])
        attrs[:supertypes] -= [:legendary] if except["legendary"] == false
        attrs[:types] = setting.include?("types") ? sym(except["types"]) : chars.types | sym(except["types"])
        attrs[:subtypes] = if setting.include?("subtypes") then set_subtypes(chars, except, setting)
                           else chars.subtypes | sym(except["subtypes"])
                           end
        attrs[:keywords] = chars.keywords | sym(except["keywords"])
        attrs[:colors] = sym(except["colors"]) if except["colors"]
        attrs[:power] = except["power"] if except.key?("power")
        attrs[:toughness] = except["toughness"] if except.key?("toughness")
        chars.with(**attrs.transform_values { it.is_a?(Array) ? it.freeze : it })
      end

      def self.sym(list) = Array(list).map(&:to_sym)

      # CR 205.1a: setting creature types replaces only the creature types; the other subtypes stay unless the card
      # types are set too (a subtype goes with its card type: "a 6/6 Dinosaur creature" is no Equipment any more).
      def self.set_subtypes(chars, except, setting)
        kept = setting.include?("types") ? [] : chars.subtypes - Mechanics::Keywords::Changeling::CREATURE_TYPES
        kept | sym(except["subtypes"])
      end

      # ---- making copies ---------------------------------------------------------------------------

      # CR 707.8, 111.1: a token that's a copy of [card, except], created under `controller`'s control.
      def create_token_copy!(values, controller, tapped: false)
        card, except = values
        memory = { "token" => true }
        memory["copy_except"] = except unless except.empty?
        create_token!(catalog.fetch(card), controller, tapped: tapped, memory: memory)
      end

      # CR 707.4, 613.2a: `obj` becomes a copy of [card, except]; no enter or leave triggers. A
      # "permanent" copy effect lasts as long as the object stays on the battlefield.
      # `controller`: whose next turn ends an "until your next turn" copy effect (CR 611.2a).
      def become_copy!(obj, values, duration: "permanent", controller: nil)
        card, except = values
        obj.memory["own_card"] ||= obj.card
        entry = { "card" => card, "except" => except, "duration" => duration, "timestamp" => next_timestamp! }
        entry["controller"] = controller if duration == "until_your_next_turn"
        (obj.memory["copy_effects"] ||= []) << entry
        obj.card = card
        emit Events::EffectStarted.new(kind: "copy", affected: [obj.id], details: { "card" => card })
      end

      # CR 707.5: a permanent entering as a copy ({"card", "except"}) is one as it enters.
      def enter_as_copy!(fresh, copy)
        fresh.memory["own_card"] = fresh.card
        fresh.memory["copy_effects"] = [copy.merge("duration" => "permanent", "timestamp" => next_timestamp!)]
        fresh.card = copy["card"]
      end

      # CR 603.12: the follow-up of an "enter as a copy" ability ("When you do, exile that card"), run once `fresh`
      # entered as a copy (Abilities::EnterAsCopy#enters_with). Its ability is on the card the permanent really is.
      def copy_follow_up!(fresh, enters)
        entry = enters && enters["copy_then"] or return
        run_follow_ups!("follow_ups" => [entry.merge("card" => own_card(fresh), "controller" => fresh.controller,
                                                     "source" => fresh.id)])
      end

      # CR 707.12: a copy of a card, created in the zone the card is in (owned by `controller`).
      def create_card_copy!(values, controller, zone)
        card, except = values
        obj = create_object(card, controller, zone)
        obj.memory["copy"] = "card"
        obj.memory["copy_except"] = except unless except.empty?
        state.zone_list(zone, controller).unshift(obj.id)
        record_result!(obj.id)
        emit Events::ZoneChanged.new(card: card, old_id: nil, new_id: obj.id, owner: name(controller),
                                     from: "none", to: zone.to_s, reason: "copy")
        obj
      end

      # CR 707.10: a copy of a spell or ability on the stack, with the same modes, X, kicker and other
      # choices, put on top of the stack by `controller` (who owns and controls it). A spell copy isn't
      # cast, an ability copy isn't activated; an ability copy has the same source (CR 707.10b) and keeps
      # what the ability knew (its trigger event, the objects paid for its costs).
      def copy_spell!(spell, controller, targets, except: {})
        card, copied = spell.ability? ? [spell.card, {}] : copiable_values(spell)
        except = except.empty? ? copied : Copies.merge_except(copied, except) # CR 707.9a
        copy = create_object(card, controller, :stack)
        if spell.ability?
          copy.kind = "ability"
          copy.source = spell.source
          copy.ability = spell.ability
        end
        copy.memory = copied_memory(spell)
        copy.memory["copy_except"] = except unless except.empty?
        redivide!(copy.memory, spell.targets, targets) # CR 115.7f (Engine::TargetCounts)
        copy.targets = targets
        copy.modes = spell.modes&.dup
        copy.x = spell.x
        copy.mana_spent = nil # CR 707.10: mana isn't copied; no mana was spent to cast a copy
        copy.paid = spell.paid&.map(&:dup)
        state.stack.unshift(copy.id)
        record_result!(copy.id)
        emit Events::SpellCopied.new(player: name(controller), object: copy.id, card: card, original: spell.id,
                                     targets: targets)
        Array(targets).flatten.compact.uniq.each { became_target!(controller, copy.id, it) } # ward (CR 702.21a)
        copy
      end

      # What a copy of a spell or ability knows: an ability's copy keeps what the ability knew, but wasn't triggered.
      def copied_memory(spell)
        return Snapshot.deep_copy(spell.memory.except("trigger_id", "ability_lki")) if spell.ability?

        Snapshot.deep_copy(spell.memory.slice("kicked", "kicked_with", "gift", "division")).merge("copy" => "spell")
      end

      # ---- zone changes and state-based actions ------------------------------------------------------

      # CR 400.7: the new object is the card itself again; a token or copy stays one. A copy of a permanent
      # spell becomes a token as it enters (CR 608.3f, 707.10f).
      def carry_copy_status!(fresh, old, to)
        fresh.memory["token"] = true if old.memory["token"]
        fresh.memory["copy_except"] = old.memory["copy_except"] if old.memory["copy_except"]
        kind = old.memory["copy"] or return
        return fresh.memory["token"] = true if kind == "spell" && to == :battlefield

        fresh.memory["copy"] = kind
      end

      # CR 704.5d, 111.7, 707.10a: tokens outside the battlefield, spell copies outside the stack and card
      # copies outside the stack and battlefield cease to exist (state-based actions).
      # Zones a token or card copy can be in (a phased-out permanent is still on the battlefield, CR 702.26d).
      STAYING = %i[battlefield stack phased_out].freeze

      def ceases_to_exist?(obj)
        return false if obj.ability?

        case obj.memory["copy"]
        when "spell" then obj.zone != :stack
        when "card" then !STAYING.include?(obj.zone) && !prepared_copy?(obj) # CR 723.3c (Engine::Faces)
        else !STAYING.include?(obj.zone) && token?(obj)
        end
      end

      # CR 514.2: "until end of turn" copy effects end (with `controller`: that player's "until your next turn"
      # ones, as their turn begins, CR 611.2a); the permanent has the copiable values of the newest copy effect
      # left, or its own.
      def end_copy_effects!(controller: nil)
        ending = lambda do |e|
          controller.nil? ? e["duration"] == "end_of_turn" : e["duration"] == "until_your_next_turn" && e["controller"] == controller
        end
        state.battlefield.each do |id|
          obj = object(id)
          effects = obj.memory["copy_effects"] or next
          next unless effects.any?(&ending)

          effects.reject!(&ending)
          obj.card = effects.last&.fetch("card") || obj.memory["own_card"]
          obj.memory.delete("copy_effects") if effects.empty?
          obj.memory.delete("own_card") if effects.empty?
          emit Events::EffectsEnded.new(count: 1)
        end
      end

      # ---- abilities granted to a card (CR 113.6b, 611.3) ----------------------------------------

      # Abilities an object gained from a resolved effect (state.effects "card_ability", lasting while it
      # stays in its zone or until end of turn), e.g. an exiled card: "granted:<granting card>:<ref>".
      def card_granted_abilities(obj)
        state.effects.filter_map do |effect|
          next unless effect["kind"] == "card_ability" && effect["affected"].include?(obj.id)

          ability = catalog.fetch(effect["card"]).ability(effect["ability"]) or next
          AbilityInstance.new(ref: "granted:#{effect["card"]}:#{effect["ability"]}", ability: ability)
        end
      end

      # Starts a "card_ability" effect; ones whose cards no longer exist are dropped.
      def grant_card_ability!(ctx, affected, card, ref, duration)
        state.effects.reject! { it["kind"] == "card_ability" && it["affected"].none? { state.objects.key?(it) } }
        duration = "while_in_zone" if duration == "permanent" # a new object is a different one (CR 400.7)
        state.effects << { "kind" => "card_ability", "timestamp" => next_timestamp!, "controller" => ctx.controller,
                           "affected" => affected, "duration" => duration, "card" => card, "ability" => ref }
        emit Events::EffectStarted.new(kind: "card_ability", affected: affected, details: { "card" => card })
      end
    end
    include Copies
  end
end
