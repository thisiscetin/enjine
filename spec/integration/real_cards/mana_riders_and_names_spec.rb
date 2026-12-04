# frozen_string_literal: true

# Real cards (spec/fixtures/cards/real/mana_riders_and_names.json), written by hand in the card DSL:
# Cavern of Souls's mana restricted to creature spells of the chosen type with an "it can't be countered" rider
# (CR 106.6, 607.2d, 101.2), Practiced Offense's "each creature target player controls" (CR 608.2b) and Deadly
# Cover-Up's search of a player's graveyard, hand and library for cards with the name of the card it exiled
# (CR 201.2, 701.23a, 701.59). The Spec cards stand in for any creature, counterspell or noncreature spell.
RSpec.describe "Real cards: mana riders and card names" do
  let(:elf) do
    { "name" => "Spec Elf", "mana_cost" => "{1}{G}", "types" => ["creature"], "subtypes" => ["elf"], "power" => 2,
      "toughness" => 2 }
  end
  let(:goblin) do
    { "name" => "Spec Goblin", "mana_cost" => "{1}{R}", "types" => ["creature"], "subtypes" => ["goblin"], "power" => 2,
      "toughness" => 1 }
  end
  let(:shifter) do
    { "name" => "Spec Shifter", "mana_cost" => "{1}{U}", "types" => ["creature"], "subtypes" => ["shapeshifter"],
      "keywords" => ["changeling"], "power" => 1, "toughness" => 1 }
  end
  let(:ritual) do
    { "name" => "Spec Insight", "mana_cost" => "{1}{U}", "types" => ["sorcery"],
      "abilities" => [{ "spell" => { "effects" => [{ "draw" => { "amount" => 1 } }] } }] }
  end
  let(:negate) do
    { "name" => "Spec Cancel", "mana_cost" => "{U}", "types" => ["instant"],
      "abilities" => [{ "spell" => { "targets" => ["spell"], "effects" => [{ "counter" => { "to" => { "target" => 0 } } }] } }] }
  end
  let(:taxing) do
    { "name" => "Spec Tax", "mana_cost" => "{U}", "types" => ["instant"],
      "abilities" => [{ "spell" => { "targets" => ["spell"],
                                     "effects" => [{ "counter_unless_pays" => { "mana" => "{3}", "to" => { "target" => 0 } } }] } }] }
  end
  let(:catalog) { Enjine::Catalog.from_definitions(CardFixtures.real_cards + [elf, goblin, shifter, ritual, negate, taxing]) }

  def board(hand: [], battlefield: [], graveyard: [], their_hand: [], their_battlefield: [], their_graveyard: [],
            their_library: [], mana: {}, their_mana: {})
    build_game(catalog) do
      turn 3, active: "alice", step: :precombat_main
      player("alice", mana_pool: mana) do
        hand(*hand) unless hand.empty?
        graveyard(*graveyard) unless graveyard.empty?
        library "Island", count: 10
        battlefield.each { battlefield it }
      end
      player("bob", mana_pool: their_mana) do
        hand(*their_hand) unless their_hand.empty?
        graveyard(*their_graveyard) unless their_graveyard.empty?
        their_library.each { library it }
        library "Island", count: 10
        their_battlefield.each { battlefield it }
      end
    end
  end

  def engine(game) = game.instance_variable_get(:@engine)
  def card_of(game, id) = game.state.object(id).card
  def cards(game, ids) = ids.map { card_of(game, it) }
  def in_hand(game, card, player = "alice") = ids_in(game, player, :hand).find { card_of(game, it) == catalog.fetch(card).id }
  def on_battlefield(game, card) = game.state.battlefield.find { card_of(game, it) == catalog.fetch(card).id }

  def resolve!(game)
    60.times do
      break if game.pending_decision.kind == "priority" && game.state.stack.empty? && game.state.pending_triggers.empty?

      game.submit(game.legal_options.find { it[:type] == "pass" } || game.legal_options.first)
    end
  end

  describe "Cavern of Souls" do
    def cavern_board(type: "elf", **)
      game = board(battlefield: ["Cavern of Souls", "Forest"], **)
      engine(game).object(on_battlefield(game, "Cavern of Souls")).memory["chosen_type"] = type if type
      Enjine::Game.import(game.export, catalog: catalog) # as if chosen as it entered
    end

    # The ref of the Cavern's mana ability at ability index `i` (1: {C}, 2: any color).
    def mana_ref_of(_game, index)
      catalog.fetch("Cavern of Souls").ability_instances.select { it.ability.mana_ability? }[index - 1].ref
    end

    def cavern_options(game)
      cavern = on_battlefield(game, "Cavern of Souls")
      game.legal_options.select { it[:type] == "activate_mana" && it[:object] == cavern }
    end

    # Casts `card`, paying with the Cavern's colored mana (`via: :colored`) or its {C} (`:colorless`), then the Forest.
    def cast_with_cavern(game, card, via: :colored)
      game.submit(type: "cast", object: in_hand(game, card))
      ref = mana_ref_of(game, via == :colored ? 2 : 1)
      game.submit(cavern_options(game).find { it[:ability] == ref && (via == :colorless || it[:mana] == "{G}" || it[:mana] == "{U}") } ||
                  cavern_options(game).find { it[:ability] == ref })
      while game.pending_decision.kind == "pay_cost"
        game.submit(game.legal_options.find { it[:type] == "pay_mana" } || game.legal_options.find { it[:type] == "activate_mana" })
      end
      game.state.stack.last
    end

    # Bob answers the spell on top with `counter`, and both pass.
    def counter_it(game, spell, counter = "Spec Cancel")
      game.submit(type: "pass")
      game.submit(type: "cast", object: in_hand(game, counter, "bob"))
      game.submit(type: "target", target: spell) if game.pending_decision.kind == "choose_target"
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
    end

    it "as it enters, its controller chooses a creature type (CR 614.12, 607.2d)" do
      game = board(hand: ["Cavern of Souls"])
      game.submit(type: "play_land", object: in_hand(game, "Cavern of Souls"))
      expect(game.pending_decision.kind).to eq("enter_choice")
      game.submit(game.legal_options.find { it[:creature_type] == "elf" })
      expect(game.state.object(on_battlefield(game, "Cavern of Souls")).memory).to include("chosen_type" => "elf")
    end

    it "a creature spell of the chosen type cast with its colored mana can't be countered (CR 106.6, 101.2)" do
      game = cavern_board(hand: ["Spec Elf"], their_hand: ["Spec Cancel"], their_mana: { U: 1 })
      elf_id = cast_with_cavern(game, "Spec Elf")
      expect(game.state.object(elf_id).memory).to include("cant_be_countered" => true)
      counter_it(game, elf_id)
      expect(game.state.stack).to eq([elf_id])
      pass_both(game)
      expect(on_battlefield(game, "Spec Elf")).not_to be_nil
      expect(cards(game, game.state.players[1].graveyard)).to eq(["spec_cancel"])
    end

    it "nor by a counter-unless-pays (CR 101.2): nothing is asked, the spell stays" do
      game = cavern_board(hand: ["Spec Elf"], their_hand: ["Spec Tax"], their_mana: { U: 1 })
      elf_id = cast_with_cavern(game, "Spec Elf")
      counter_it(game, elf_id, "Spec Tax")
      game.submit(type: "decline") if game.pending_decision.kind == "effect_choice"
      expect(game.state.stack).to eq([elf_id])
    end

    it "the same spell paid with its {C} can be countered" do
      game = cavern_board(hand: ["Spec Elf"], their_hand: ["Spec Cancel"], their_mana: { U: 1 })
      elf_id = cast_with_cavern(game, "Spec Elf", via: :colorless)
      expect(game.state.object(elf_id).memory).not_to include("cant_be_countered")
      counter_it(game, elf_id)
      expect(game.state.stack).to be_empty
      expect(cards(game, game.state.players[0].graveyard)).to eq(["spec_elf"])
    end

    it "the colored mana can't pay for a creature spell of another type, nor a noncreature spell (CR 106.6)" do
      game = cavern_board(hand: ["Spec Goblin", "Spec Insight"])
      goblin = in_hand(game, "Spec Goblin")
      insight = in_hand(game, "Spec Insight")
      expect(game.legal_options.none? { it[:type] == "cast" && [goblin, insight].include?(it[:object]) }).to be(true)
    end

    it "a changeling has every creature type, so it's of the chosen type (CR 702.73a)" do
      game = cavern_board(hand: ["Spec Shifter"], their_hand: ["Spec Cancel"], their_mana: { U: 1 })
      shifter = cast_with_cavern(game, "Spec Shifter")
      counter_it(game, shifter)
      expect(game.state.stack).to eq([shifter])
    end

    it "with no type chosen, its colored mana pays for nothing" do
      game = cavern_board(type: nil, hand: ["Spec Shifter", "Spec Elf"])
      expect(game.legal_options.none? { it[:type] == "cast" && it[:object] == in_hand(game, "Spec Shifter") }).to be(true)
      game.submit(type: "cast", object: in_hand(game, "Spec Elf")) # {1}{G}: the Forest and the Cavern's {C}
      expect(cavern_options(game).map { it[:ability] }.uniq).to eq([mana_ref_of(game, 1)])
    end

    it "mana in the pool keeps the chosen type after the Cavern leaves, and survives a snapshot (CR 106.6, 400.7)" do
      game = cavern_board(hand: ["Spec Elf", "Spec Goblin"])
      game.submit(cavern_options(game).find { it[:ability] == mana_ref_of(game, 2) && it[:mana] == "{G}" })
      expect(game.state.players[0].restricted_mana.first["spend_only"])
        .to eq("spells" => { "types" => ["creature"], "subtypes" => ["elf"] }, "cant_be_countered" => true)
      engine(game).move!(on_battlefield(game, "Cavern of Souls"), :graveyard, reason: "put")
      game = Enjine::Game.import(game.export, catalog: catalog)
      expect(game.legal_options.none? { it[:type] == "cast" && it[:object] == in_hand(game, "Spec Goblin") }).to be(true)
      game.submit(type: "cast", object: in_hand(game, "Spec Elf"))
      while game.pending_decision.kind == "pay_cost"
        game.submit(game.legal_options.find { it[:type] == "pay_mana" } || game.legal_options.find { it[:type] == "activate_mana" })
      end
      expect(game.state.object(game.state.stack.last).memory).to include("cant_be_countered" => true)
    end

    it "rejects the rider without spells to apply to" do
      bad = { "name" => "Spec Bad Cavern", "types" => ["land"],
              "abilities" => [{ "mana" => { "cost" => ["tap"], "color" => "any_one",
                                            "spend_only" => { "abilities" => "card", "cant_be_countered" => true } } }] }
      expect { Enjine::Catalog.from_definitions([bad]) }.to raise_error(Enjine::InvalidCardDefinition, /needs "spells"/)
      bad["abilities"][0]["mana"]["spend_only"] = { "spells" => "card", "cant_be_countered" => 1 }
      expect { Enjine::Catalog.from_definitions([bad]) }.to raise_error(Enjine::InvalidCardDefinition, /must be true/)
    end
  end

  describe "Practiced Offense" do
    def offense_board(**)
      board(hand: ["Practiced Offense"], mana: { W: 1, C: 2 }, battlefield: ["Spec Elf", "Spec Goblin"],
            their_battlefield: ["Spec Shifter"], **)
    end

    def cast_offense(game, player:, creature:, choice:)
      game.submit(type: "cast", object: in_hand(game, "Practiced Offense") || game.legal_options.find { it[:type] == "cast" }[:object])
      game.submit(type: "target", target: game.legal_options.find { it[:target].to_s.include?(player) }[:target])
      game.submit(type: "target", target: creature)
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
      expect(game.pending_decision.kind).to eq("effect_choice")
      game.submit(game.legal_options.find { it.values.include?(choice) })
      resolve!(game)
    end

    def counters(game, card) = game.state.object(on_battlefield(game, card)).counters.fetch("+1/+1", 0)

    it "puts a +1/+1 counter on each creature the target player controls only (CR 608.2b), and grants the choice" do
      game = offense_board
      cast_offense(game, player: "alice", creature: on_battlefield(game, "Spec Shifter"), choice: "lifelink")
      expect([counters(game, "Spec Elf"), counters(game, "Spec Goblin"), counters(game, "Spec Shifter")]).to eq([1, 1, 0])
      shifter = engine(game).chars(on_battlefield(game, "Spec Shifter"))
      expect([shifter.keyword?(:lifelink), shifter.keyword?(:double_strike)]).to eq([true, false])
    end

    it "targeting the opponent counts their creatures; double strike chosen" do
      game = offense_board
      cast_offense(game, player: "bob", creature: on_battlefield(game, "Spec Elf"), choice: "double_strike")
      expect([counters(game, "Spec Elf"), counters(game, "Spec Goblin"), counters(game, "Spec Shifter")]).to eq([0, 0, 1])
      expect(engine(game).chars(on_battlefield(game, "Spec Elf")).keyword?(:double_strike)).to be(true)
    end

    it "with the creature target gone, the counters are still put (CR 608.2b)" do
      game = offense_board
      game.submit(type: "cast", object: in_hand(game, "Practiced Offense"))
      game.submit(type: "target", target: game.legal_options.find { it[:target].to_s.include?("bob") }[:target])
      game.submit(type: "target", target: on_battlefield(game, "Spec Elf"))
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      engine(game).move!(on_battlefield(game, "Spec Elf"), :graveyard, reason: "put")
      resolve!(game)
      expect(counters(game, "Spec Shifter")).to eq(1)
    end

    it "is cast again with flashback {1}{W} from the graveyard (CR 702.34a)" do
      game = board(graveyard: ["Practiced Offense"], mana: { W: 1, C: 1 }, battlefield: ["Spec Elf"])
      cast = game.legal_options.find { it[:type] == "cast" } or raise "no flashback: #{game.legal_options}"
      game.submit(cast)
      game.submit(type: "target", target: game.legal_options.find { it[:target].to_s.include?("alice") }[:target])
      game.submit(type: "target", target: on_battlefield(game, "Spec Elf"))
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      resolve!(game)
      expect(counters(game, "Spec Elf")).to eq(1)
      expect(cards(game, game.state.exile)).to eq(["practiced_offense"])
    end

    it "rejects a controller selector that isn't a target" do
      bad = { "name" => "Spec Bad Offense", "mana_cost" => "{W}", "types" => ["sorcery"],
              "abilities" => [{ "spell" => { "targets" => ["player"], "effects" => [
                { "add_counters" => { "counter" => "+1/+1", "to" => { "each" => "creature", "controller" => { "target" => 1 } } } }
              ] } }] }
      expect { Enjine::Catalog.from_definitions([bad]) }.to raise_error(Enjine::InvalidCardDefinition, /declared targets/)
      bad["abilities"][0]["spell"]["effects"][0]["add_counters"]["to"]["controller"] = { "result" => 0 }
      expect { Enjine::Catalog.from_definitions([bad]) }.to raise_error(Enjine::InvalidCardDefinition, /controller/)
    end
  end

  describe "Deadly Cover-Up" do
    # Alice's graveyard holds 6 mana value of evidence; Bob has Spec Goblins in each zone.
    def coverup_board(evidence: true, their_graveyard: ["Spec Goblin", "Spec Elf"])
      board(hand: ["Deadly Cover-Up"], mana: { B: 2, C: 3 }, graveyard: evidence ? ["Spec Elf", "Spec Elf", "Spec Insight"] : [],
            battlefield: ["Spec Elf"], their_battlefield: ["Spec Goblin"], their_graveyard: their_graveyard,
            their_hand: ["Spec Goblin", "Spec Goblin", "Spec Cancel"], their_library: ["Spec Goblin"])
    end

    def cast_coverup(game, collect: true)
      game.submit(type: "cast", object: in_hand(game, "Deadly Cover-Up"))
      if game.pending_decision.kind == "choose_kicker"
        game.submit(collect ? { type: "kick" } : game.legal_options.find { it[:type] != "kick" })
        game.submit(game.legal_options.find { it[:object] }) while collect && game.pending_decision.kind == "choose_cost" &&
                                                                   game.legal_options.any? { it[:object] }
        game.submit(type: "done") if game.pending_decision.kind == "choose_cost"
      end
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
    end

    def choose(game, card, zone)
      id = game.state.players[1].public_send(zone).find { card_of(game, it) == catalog.fetch(card).id }
      game.submit(type: "choose", object: id)
    end

    def bob = game.state.players[1]

    it "exiles the chosen card, then any number of cards with its name from its owner's graveyard, hand and library; " \
       "that player shuffles and draws one per card exiled from their hand (CR 201.2, 701.23a, 701.24a)" do
      game = coverup_board
      cast_coverup(game)
      expect(game.state.battlefield).to be_empty # destroy all creatures
      bob = game.state.players[1]
      choose(game, "Spec Goblin", :graveyard) # the Spec Goblin that was already there, or the one just destroyed
      expect(game.pending_decision.kind).to eq("effect_choice")
      offered = game.legal_options.filter_map { it[:object] }.map { [card_of(game, it), game.state.object(it).zone] }
      expect(offered).to contain_exactly(["spec_goblin", :graveyard], ["spec_goblin", :hand], ["spec_goblin", :hand],
                                         ["spec_goblin", :library])
      game.legal_options.filter_map { it[:object] }.each { game.submit(type: "choose", object: it) }
      game.submit(type: "done") if game.pending_decision.kind == "effect_choice"
      resolve!(game)
      expect(cards(game, game.state.exile).tally).to include("spec_goblin" => 5)
      expect(bob.library.map { card_of(game, it) }).not_to include("spec_goblin")
      expect(bob.hand.size).to eq(3) # Spec Cancel, plus a card drawn for each of the two exiled from the hand
      expect(bob.graveyard.map { card_of(game, it) }).to eq(["spec_elf"])
    end

    it "may exile none of the others: nothing is drawn" do
      game = coverup_board
      cast_coverup(game)
      choose(game, "Spec Goblin", :graveyard)
      game.submit(type: "done")
      resolve!(game)
      expect(game.state.players[1].hand.size).to eq(3)
      expect(cards(game, game.state.exile).count("spec_goblin")).to eq(1)
    end

    it "without evidence collected, only the creatures are destroyed" do
      game = coverup_board(evidence: false)
      cast_coverup(game, collect: false)
      resolve!(game)
      expect(game.state.battlefield).to be_empty
      expect(game.state.exile).to be_empty
      expect(game.state.players[1].hand.size).to eq(3)
    end

    it "with an empty opponent graveyard, the creature just destroyed can be the exiled card" do
      game = coverup_board(their_graveyard: [])
      cast_coverup(game)
      expect(game.pending_decision.kind).to eq("effect_choice")
      choose(game, "Spec Goblin", :graveyard)
      expect(game.legal_options.filter_map { it[:object] }.size).to eq(3)
      game.submit(type: "done")
      resolve!(game)
      expect(game.state.players[1].hand.size).to eq(3)
    end

    it "with nothing in the opponent's graveyard, nothing is searched, shuffled or drawn" do
      game = board(hand: ["Deadly Cover-Up"], mana: { B: 2, C: 3 }, graveyard: ["Spec Elf", "Spec Elf", "Spec Insight"],
                   their_hand: ["Spec Goblin"], their_library: ["Spec Goblin"])
      library = game.state.players[1].library.dup
      cast_coverup(game)
      resolve!(game)
      expect(game.state.players[1].library).to eq(library)
      expect(game.state.players[1].hand.size).to eq(1)
    end

    it "rejects a same_name_as result that isn't an effect index, and a zone without a player selector" do
      spell = lambda do |effect|
        { "name" => "Spec Bad Search", "mana_cost" => "{B}", "types" => ["sorcery"],
          "abilities" => [{ "spell" => { "effects" => [{ "mill" => { "amount" => 1 } }, { "choose_cards" => effect }] } }] }
      end
      bad = spell.call("from" => { "library" => "you" }, "for" => { "same_name_as" => { "result" => -1 } }, "put" => "exile")
      expect { catalog_with(bad) }.to raise_error(Enjine::InvalidCardDefinition, /same_name_as.result/)
      bad = spell.call("from" => { "graveyard" => "you", "library" => 3 }, "for" => "card", "put" => "exile")
      expect { catalog_with(bad) }.to raise_error(Enjine::InvalidCardDefinition, /from.library/)
    end

    it "a same-name search with an index past the list's effects matches nothing" do
      spec = Enjine::Mechanics::CardSpec.build({ "same_name_as" => { "result" => 4 } }, [], "for")
      game = coverup_board
      ctx = Enjine::Mechanics::EffectContext.new(0, nil, nil, [], [[]])
      elf = game.state.players[1].graveyard.first
      expect(spec.match?(engine(game), game.state.object(elf), ctx)).to be(false)
      expect(spec.to_s).to include("the same name as the card from effect #5")
    end
  end
end
