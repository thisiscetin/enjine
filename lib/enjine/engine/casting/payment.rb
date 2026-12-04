# frozen_string_literal: true

module Enjine
  class Engine
    # Paying mana one decision at a time (CR 601.2g-h, 605.3a), shared by casting/activating (a
    # "cast" frame) and costs paid while a spell or ability resolves (a "pay" frame, CR 118.12).
    #
    # The frame holds what is left to pay ("remaining": generic, one key per color, and "hybrid":
    # the hybrid symbols still unpaid, CR 107.4e), the pool before payment started ("pool") and the
    # sources tapped for it ("tapped"), so an unfinished payment can be rewound (CR 734.1). Once a
    # mana ability with a cost other than {T} has been activated (a Treasure's sacrifice), the payment
    # is "irreversible": it can't be cancelled any more, and only choices that keep the rest payable
    # are offered. Should it still have no choice left, it may be cancelled after all (#stuck?), keeping
    # the mana abilities activated (#refund_payment!).
    module Payment
      # The payment in progress: the top frame (a cast or a pay frame while a casting decision is pending).
      def payment = state.frames.last

      # Whether the process on top can still be rewound with a "cancel" option.
      def cancellable?
        frame = payment
        !frame.nil? && frame["kind"] != "trigger" && !frame["irreversible"]
      end

      # ---- the remaining cost ---------------------------------------------------------

      def remaining_hash(cost)
        rem = { "generic" => cost&.generic.to_i }
        cost&.colored&.each { |color, n| rem[color.to_s] = n }
        rem["hybrid"] = cost.hybrid.map { |pair| pair.map(&:to_s) } unless cost.nil? || cost.hybrid.empty?
        rem
      end

      def remaining_cost(rem)
        colored = rem.except("generic", "hybrid").transform_keys(&:to_sym).reject { |_, n| n.zero? }
        Mana::Cost.new(generic: rem["generic"], colored: colored,
                       hybrid: rem.fetch("hybrid", []).map { |pair| pair.map(&:to_sym) })
      end

      def remaining_left?(rem) = remaining_cost(rem).mana_value.positive?

      # What is still to pay, as mana symbols.
      def remaining_text(frame = payment) = remaining_cost(frame["remaining"]).to_s

      # ---- paying from the pool ----------------------------------------------------------

      # What the payment is for, deciding where restricted mana may be spent (CR 106.6) and whether any
      # mana may pay any symbol (CR 609.4b, a permission's `any_mana_type`): {"spell" => id} or
      # {"ability" => source id}, plus "any_type"; nil for a cost paid while resolving (CR 118.12).
      def payment_purpose(frame)
        waterbend = frame["waterbend"] ? { "waterbend" => frame["waterbend"] } : {} # CR 701.67b (Engine::Waterbending)
        return (waterbend unless waterbend.empty?) unless frame["type"] == "cast"

        purpose = frame["kind"] == "spell" ? { "spell" => frame["object"] } : { "ability" => frame["source"] }
        purpose["any_type"] = true if frame.dig("method", "any_mana_type")
        purpose.merge(waterbend)
      end

      # Pool mana that can pay part of the remaining cost (CR 601.2h): `{type: "pay_mana", mana: "R"}`, and
      # `restricted: i` for restricted mana (entry i of the restricted pool) that may be spent here.
      def payable_mana_options
        frame = payment
        pl = player(frame["player"])
        any = payment_purpose(frame)&.[]("any_type") == true
        # Once a mana can go somewhere, some place keeps the rest payable (pay_mana! picks it), so no
        # pool mana can strand an irreversible payment.
        plain = pl.mana_pool.filter_map do |type, n|
          { type: "pay_mana", mana: type.to_s } if n.positive? && !pay_slots(frame["remaining"], type.to_s, any: any).empty?
        end
        plain + sourced_mana_options(pl, plain) + restricted_mana_options(frame, pl, any)
      end

      # When pool mana of a type both remembers a source (an artifact's, CR 106.6) and doesn't, which one is spent
      # matters ("if mana from a Treasure was spent"): `from: i` spends the mana entry i of pool_sources stands for.
      # (Plain `pay_mana` spends mana without a source first.)
      def sourced_mana_options(player, plain)
        types = plain.map { it[:mana] }.select { unsourced_mana(player, it).positive? }
        seen = []
        (player.pool_sources || []).each_with_index.filter_map do |entry, i|
          next if seen.include?(entry) || !types.include?(entry["mana"])

          seen << entry
          { type: "pay_mana", mana: entry["mana"], from: i }
        end
      end

      # One option per distinct restricted mana that may be spent on this payment.
      def restricted_mana_options(frame, player, any)
        purpose = payment_purpose(frame)
        seen = []
        player.restricted_mana.each_with_index.filter_map do |entry, i|
          next if seen.include?(entry) || !spendable?(entry, purpose) ||
                  pay_slots(frame["remaining"], entry["mana"], any: any).empty?

          seen << entry
          { type: "pay_mana", mana: entry["mana"], restricted: i }
        end
      end

      # Where one mana of `type` can go: a colored symbol (its own, or any with "any_type"), a hybrid symbol
      # that includes it, generic mana, or half of a {2/B}. [[:color, key], [:hybrid, i], [:generic], [:two_generic, i]].
      def pay_slots(rem, type, any: false)
        slots = (any ? Mana::TYPES.map(&:to_s) : [type]).filter_map { [:color, it] if rem.fetch(it, 0).positive? }
        hybrid = rem.fetch("hybrid", [])
        hybrid.each_with_index { |pair, i| slots << [:hybrid, i] if any || pair.include?(type) }
        slots << [:generic] if rem["generic"].positive?
        # CR 107.4e: other mana pays {2/B} as two generic mana: one now, {1} still to pay.
        hybrid.each_with_index { |pair, i| slots << [:two_generic, i] if Mana.mono_hybrid?(pair) }
        slots
      end

      # Spends one mana (restricted entry `restricted`, or a plain one); it pays the first slot that keeps
      # the rest payable (a hybrid symbol the other color could also pay waits for it), deterministically.
      # `from`: the pool_sources entry of the pool mana spent (#sourced_mana_options).
      def pay_mana!(type, restricted = nil, from = nil)
        frame = payment
        pl = player(frame["player"])
        slots = pay_slots(frame["remaining"], type, any: payment_purpose(frame)&.[]("any_type") == true)
        slot = slots.find { completable_after_paying?(frame, type, it, restricted) } || slots.first
        entry = restricted ? pl.restricted_mana.delete_at(restricted) : spend_pool_mana!(pl, type, from)
        frame["remaining"] = after_paying(frame["remaining"], slot)
        (frame["spent"] ||= []) << type # what was spent matters later (sunburst, CR 702.44a; 609.4b: its real type)
        (frame["spent_from"] ||= []) << entry["from"] if entry&.key?("from") # "if mana from a Treasure was spent"
        frame["uncounterable"] = true if frame["kind"] == "spell" && Mechanics::SpendOnly.uncounterable?(entry) # CR 106.6, 101.2
        (frame["refund"] ||= []) << { "mana" => type, (restricted ? "restricted" : "source") => entry }.compact # #refund_payment!
        emit Events::ManaPaid.new(player: name(frame["player"]), mana: "{#{type}}", object: frame["object"])
        ask!(nil)
      end

      # Spends one pool mana of `type`: the one pool_sources entry `from` stands for, else one without a source, else
      # one with. Returns the entry of its source, or nil.
      def spend_pool_mana!(player, type, from)
        from ||= (player.pool_sources || []).index { it["mana"] == type } unless unsourced_mana(player, type).positive?
        player.mana_pool[type.to_sym] -= 1
        from && player.pool_sources.delete_at(from)
      end

      def after_paying(rem, slot)
        rem = Snapshot.deep_copy(rem)
        case slot.first
        when :color then rem[slot.last] -= 1
        when :hybrid then rem["hybrid"].delete_at(slot.last)
        when :two_generic
          rem["hybrid"].delete_at(slot.last)
          rem["generic"] += 1
        else rem["generic"] -= 1
        end
        rem.delete("hybrid") if rem["hybrid"] && rem["hybrid"].empty?
        rem
      end

      def completable_after_paying?(frame, type, slot, restricted)
        pl = player(frame["player"])
        pool = pl.mana_pool.dup
        rest = pl.restricted_mana.dup
        restricted ? rest.delete_at(restricted) : pool[type.to_sym] -= 1
        payable_with?(frame, remaining_cost(after_paying(frame["remaining"], slot)), pool, payment_reserved(frame),
                      restricted: rest)
      end

      # ---- mana abilities during payment (CR 601.2g, 605.3a) ---------------------------------

      # Mana ability activation options usable during payment: not a source the spell or ability still
      # needs for one of its own costs ({T}, or a cost that sacrifices or exiles it), unless the mana
      # ability only taps it and the cost doesn't; not a source of restricted mana that can't be spent
      # here; and, once the payment is irreversible, only activations that keep the rest payable.
      def payment_mana_options
        frame = payment
        purpose = payment_purpose(frame)
        sources = all_mana_sources(frame["player"]).reject do |id, ref|
          spend_only = chars(id).ability(ref).spend_only
          reserved_for_cost?(frame, id, ref) || (spend_only && !spend_only.bound(self, id).allows?(self, purpose))
        end
        mana_activation_options(sources).select do |option|
          id = option[:object]
          next false if option[:tap] && reserved_helper?(frame, option[:tap]) # Engine::ManaHelpers
          next !frame["irreversible"] && !irreversible_mana_ability?(id, option[:ability]) if chars(id).ability(option[:ability]).mana_cost

          (!frame["irreversible"] && !irreversible_mana_ability?(id, option[:ability])) ||
            completable_after_activating?(frame, option)
        end
      end

      # A mana ability that can't be undone (Abilities::ManaAbility#irreversible?).
      def irreversible_mana_ability?(id, ref) = chars(id).ability(ref).irreversible?

      # A permanent the spell or ability being paid for still needs, which a mana ability can't tap for its cost.
      def reserved_helper?(frame, id) = id == payment_excluded_source(frame) || payment_reserved(frame).include?(id)

      def reserved_for_cost?(frame, id, ref)
        return true if id == payment_excluded_source(frame)

        payment_reserved(frame).include?(id) && chars(id).ability(ref).costs.any? { !it.is_a?(Mechanics::Costs::Tap) }
      end

      # Permanents a cost of the spell or ability will still use: its source when it has a non-mana cost
      # about itself, and permanents chosen for a cost paid when it becomes cast (CR 601.2h).
      def payment_reserved(frame)
        return [] unless frame["type"] == "cast"

        reserved = (frame["paid"] || []).map { it["object"] }
        reserved << frame["source"] if frame["kind"] == "ability" && casting_ability.costs.any? { it.respond_to?(:uses_source?) }
        reserved
      end

      def completable_after_activating?(frame, option)
        id = option[:object]
        ability = chars(id).ability(option[:ability])
        # A mana ability that would add nothing (mana: "") produces none.
        produced = (option[:mana] ? Mana.parse_produce(option[:mana], [], "mana") : ability.outcomes(self, object(id)).first) || []
        pool = player(frame["player"]).mana_pool.dup
        rest = player(frame["player"]).restricted_mana
        if ability.spend_only
          rest += produced.map { { "mana" => it.to_s, "spend_only" => ability.spend_only.bound(self, id).data } }
        else
          produced.each { pool[it] += 1 }
        end
        used = [id, tapped_granter(option[:ability], ability), option[:tap]].compact
        later = units_after_activating(id, option[:ability], ability) # ManaSources: it may be activated again
        payable_with?(frame, remaining_cost(frame["remaining"]), pool, payment_reserved(frame) + used, restricted: rest, extra: later)
      end

      # CR 605.3: activating a mana ability while paying. One whose costs include more than {T} (a
      # sacrifice, life, a discard) can't be undone, so the payment stops being cancellable. Tapping the
      # permanent that granted it can (CR 734.1: it is untapped with the source).
      def tap_for_payment!(id, ability_ref, mana = nil, helper = nil)
        frame = payment
        frame["irreversible"] = true if irreversible_mana_ability?(id, ability_ref)
        granter = tapped_granter(ability_ref, chars(id).ability(ability_ref))
        activate_mana_ability!(frame["player"], id, ability_ref, mana, helper)
        tapped = [id, granter, helper].compact # the helper tapped for its cost (Engine::ManaHelpers)
        frame["tapped"].push(*tapped)
        (frame["mana_tapped"] ||= []).push(*tapped) # kept tapped by #refund_payment!
        ask!(nil)
      end

      # Whether `cost` can be paid from `pool` (and the `restricted` pool) plus the player's untapped
      # sources, minus `excluded` and a source the ability taps for its own cost, for the payment `frame`.
      def payable_with?(frame, cost, pool, excluded, restricted:, extra: [])
        return true if cost.mana_value.zero?

        index = frame["player"]
        excluded = [*excluded, payment_excluded_source(frame)].compact
        purpose = payment_purpose(frame)
        units = extra + pool_units(index, pool, purpose, restricted) + source_units(index, excluded, purpose) +
                convoke_units(index, purpose, excluded) + # CR 702.51a (Engine::AltCasting)
                waterbend_units(index, purpose, excluded) # CR 701.67a (Engine::Waterbending)
        covers?(cost, units)
      end

      # ---- cancelling ----------------------------------------------------------------------

      # The "cancel" option of a payment decision: rewinds a cast, or declines a resolution payment.
      def cancel_payment!
        payment["type"] == "cast" ? cancel_casting! : decline_payment!
      end

      # Undoes the mana abilities activated for the payment (CR 734.1): untaps their sources and restores
      # the pool. Abilities that triggered meanwhile didn't trigger (CR 734.1).
      def rewind_payment!(frame)
        return refund_payment!(frame) if frame["irreversible"]

        untap_for_rewind!(frame["tapped"])
        player(frame["player"]).mana_pool = Mana::TYPES.to_h { |t| [t, frame["pool"].fetch(t.to_s, 0)] }
        player(frame["player"]).restricted_mana = Snapshot.deep_copy(frame["restricted"]) if frame["restricted"]
        player(frame["player"]).pool_sources = Snapshot.deep_copy(frame["pool_sources"]) if frame.key?("pool_sources")
        state.pending_triggers.select! { frame["triggers_before"].include?(it["id"]) }
      end

      def untap_for_rewind!(ids)
        ids.select { state.objects.key?(it) }.each do |id|
          object(id).tapped = false
          emit Events::Untapped.new(object: id)
        end
      end

      # Rewinding an irreversible payment (one that can't be finished, #stuck?). CR 734.1 lets the player reverse the
      # mana abilities activated meanwhile, but one with a cost such as life or a sacrifice can't be undone here, so
      # none is: their sources stay tapped and their mana stays in the pool, and the mana spent on this payment goes
      # back to the pool. What else it tapped (convoke, waterbend, a cost's choices) is untapped.
      def refund_payment!(frame)
        untap_for_rewind!(frame["tapped"] - frame.fetch("mana_tapped", []))
        pl = player(frame["player"])
        frame.fetch("refund", []).each do |spent|
          next pl.restricted_mana << Snapshot.deep_copy(spent["restricted"]) if spent["restricted"]

          pl.mana_pool[spent["mana"].to_sym] += 1
          (pl.pool_sources ||= []) << Snapshot.deep_copy(spent["source"]) if spent["source"]
        end
      end

      # Whether the payment or cost choice in progress has no legal choice left: it was made irreversible (CR 605.3a)
      # and can't be finished. It can then still be rewound (CR 734.1, #refund_payment!), so a decision always has
      # an option.
      def stuck?(options) = options.empty? && !payment.nil? && payment["kind"] != "trigger"

      # ---- countering (CR 701.6) ----------------------------------------------------------------

      # CR 701.6a: a countered spell goes to its owner's graveyard; a countered ability ceases to exist.
      # "This spell can't be countered", "Spells [and abilities] you control can't be countered" and a spell cast with mana
      # whose rider says so (memory "cant_be_countered", CR 106.6) win (CR 101.2).
      # `exile`: "If that spell is countered this way, exile it instead of putting it into its owner's graveyard"
      # (CR 614.1a). Returns whether it was countered.
      def counter!(id, exile: false)
        obj = object(id)
        return false if obj.ability? && player_rule?(obj.controller, "abilities_cant_be_countered")
        return false if !obj.ability? && (chars(obj).keyword?(:cant_be_countered) || obj.memory["cant_be_countered"] ||
                                          player_rule?(obj.controller, "spells_cant_be_countered", obj))

        if obj.ability?
          emit Events::AbilityCountered.new(object: id, card: obj.card, source: obj.source)
          remove_stack_object!(id)
        else
          move!(id, exile ? :exile : :graveyard, reason: "countered")
        end
        true
      end

      # ---- paying while resolving (CR 118.12) -------------------------------------------------

      # Starts paying `cost` for an effect that is resolving; Effects::Payment learns the outcome as an
      # answer ("paid" or "declined") when the pay frame is done.
      # `waterbend`: the generic mana of a waterbend cost that tapping may pay (CR 701.67a, Engine::Waterbending).
      # `special`: the cost of a special action ({"object", "ability"}, Actions::SpecialAction), taken once paid.
      def begin_payment!(index, cost, object, waterbend: nil, special: nil)
        state.frames << { "type" => "pay", "player" => index, "object" => object, "remaining" => remaining_hash(cost),
                          "pool" => player(index).mana_pool.transform_keys(&:to_s), "tapped" => [],
                          "restricted" => Snapshot.deep_copy(player(index).restricted_mana),
                          "pool_sources" => Snapshot.deep_copy(player(index).pool_sources),
                          "triggers_before" => state.pending_triggers.map { it["id"] },
                          "waterbend" => waterbend, "special" => special }.compact
        ask!(nil)
      end

      def continue_payment!(frame)
        if remaining_left?(frame["remaining"])
          ask!("kind" => "pay_cost", "player" => frame["player"], "remaining" => remaining_text(frame))
          return :wait
        end
        finish_payment!(frame, "paid")
      end

      def decline_payment!
        frame = payment
        rewind_payment!(frame)
        state.frames.delete(frame)
        ask!(nil)
        finish_payment!(frame, "declined")
      end

      def finish_payment!(frame, outcome)
        waterbent!(frame) if outcome == "paid" # CR 701.67c (Engine::Waterbending)
        emit Events::PaymentFinished.new(player: name(frame["player"]), object: frame["object"], outcome: outcome)
        return finish_special_action!(frame, outcome) if frame["special"]

        resolving = state.frames.rfind { it["type"] == "resolve" }
        locals = resolving["locals"][resolving["pc"].to_s]
        locals = locals["child"] while locals["child"]
        (locals["answers"] ||= []) << { "type" => outcome }
        :done
      end

      # CR 116.2f, 116.2h, 116.3: the special action is taken once its cost is paid; either way the player
      # receives priority again.
      def finish_special_action!(frame, outcome)
        index = frame["player"]
        special = frame["special"]
        if outcome == "paid" && state.objects.key?(special["object"])
          obj = object(special["object"])
          if special["unlock"] then unlock_door!(obj, special["unlock"], index) # CR 709.5e (Engine::Rooms)
          elsif special["face_up"] then turn_face_up!(obj, index) # CR 116.2b (Engine::FaceDownPermanents)
          else chars(obj).ability(special["ability"]).special!(self, obj, index)
          end
        end
        action_taken!(index)
        :done
      end
    end

    include Payment
  end

  module Events
    PaymentFinished = define(:payment_finished, :player, :object, :outcome) # CR 118.12: paid or declined
    AbilityCountered = define(:ability_countered, :object, :card, :source) # CR 701.6a
  end

  module Frames
    # Paying a cost while a spell or ability resolves (CR 118.12, 701.6), e.g. "counter it unless its
    # controller pays {2}". The payer may activate mana abilities (CR 605.3a).
    class Pay < Base
      def self.step(engine, frame) = engine.continue_payment!(frame)
      def self.decisions = %w[pay_cost]
    end
    register("pay", Pay)
  end
end
