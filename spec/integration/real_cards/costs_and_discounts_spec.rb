# frozen_string_literal: true

# Real cards from spec/fixtures/cards/real/costs_and_discounts.json, written by hand in the card DSL.
# Gene Pollinator and Springleaf Drum: a mana ability whose cost also taps another permanent the player chooses
# (CR 605.3a, 602.2b, 601.2h, 302.6); each activation option names it (`tap`, Engine::ManaHelpers).
# Momo, Friendly Flier: a cost modifier for only the first non-Lemur creature spell with flying cast during each of
# your turns (CR 601.2f, 601.2i). The Spec creatures are {1}{W} stand-ins.
# Torch the Tower: bargain (CR 702.166) and "if a permanent dealt damage by this would die this turn, exile it
# instead" (`deal_damage` `exile_if_dies`, CR 614.1a, 700.4).
RSpec.describe "Real cards: costs and discounts" do
  def creature(name, subtypes: ["bird"], keywords: ["flying"])
    { "name" => name, "mana_cost" => "{1}{W}", "types" => ["creature"], "subtypes" => subtypes, "power" => 1,
      "toughness" => 1, "keywords" => keywords }
  end

  let(:spec_creatures) do
    [creature("Spec Hawk"), creature("Spec Lemur Glider", subtypes: ["lemur"]),
     creature("Spec Flash Hawk", keywords: %w[flying flash]), creature("Spec Footsoldier", keywords: []),
     creature("Spec Shapeshifter Flyer", subtypes: [], keywords: %w[flying changeling])]
  end
  let(:spec_torch_helpers) do
    [{ "name" => "Spec Trinket", "mana_cost" => "{1}", "types" => ["artifact"] },
     { "name" => "Spec Murder", "mana_cost" => "{B}", "types" => ["instant"],
       "abilities" => [{ "spell" => { "targets" => ["creature"], "effects" => [{ "destroy" => { "to" => { "target" => 0 } } }] } }] },
     { "name" => "Spec Shield", "mana_cost" => "{W}", "types" => ["enchantment"],
       "abilities" => [{ "prevent_damage" => { "to" => { "each" => "creature", "controller" => "you" } } }] }]
  end
  let(:catalog) { Enjine::Catalog.from_definitions(CardFixtures.real_cards + CardFixtures.cards + spec_creatures + spec_torch_helpers) }

  def board(battlefield: [], sick: [], hand: [], mana: {}, active: "alice", their_battlefield: [])
    build_game(catalog) do
      turn 3, active: active, step: :precombat_main
      player("alice", mana_pool: mana) do
        hand(*hand) unless hand.empty?
        library "Island", count: 10
        battlefield.each { battlefield it }
        sick.each { battlefield it, controlled_since: 3 }
      end
      player("bob") do
        library "Island", count: 10
        their_battlefield.each { battlefield it }
      end
    end
  end

  def id(game, card, zone: :battlefield, player: "alice", nth: 0)
    mine = game.state.battlefield.select { game.state.object(it).controller == game.names.index(player) }
    ids = zone == :battlefield ? mine : ids_in(game, player, zone)
    ids.select { game.state.object(it).card == catalog.fetch(card).id }.fetch(nth)
  end

  def mana_options(game, card)
    game.legal_options.select { it[:type] == "activate_mana" && game.state.object(it[:object]).card == catalog.fetch(card).id }
  end

  def castable?(game, card) = game.legal_options.any? { it[:type] == "cast" && it[:object] == id(game, card, zone: :hand) }

  def tapped?(game, card, nth: 0) = game.state.object(id(game, card, nth: nth)).tapped

  describe "Springleaf Drum" do
    it "taps itself and a creature you control for one mana of any color, one option per creature and color (CR 605.3a)" do
      game = board(battlefield: ["Springleaf Drum", "Grizzly Bears", "Forest"])
      options = mana_options(game, "Springleaf Drum")
      expect(options.map { it[:tap] }.uniq).to eq([id(game, "Grizzly Bears")])
      expect(options.map { it[:mana] }).to match_array(%w[{W} {U} {B} {R} {G}])

      game.submit(options.find { it[:mana] == "{R}" })
      expect(game.state.players[0].mana_pool[:R]).to eq(1)
      expect([tapped?(game, "Springleaf Drum"), tapped?(game, "Grizzly Bears"), tapped?(game, "Forest")]).to eq([true, true, false])
    end

    it "may tap a creature that came under your control this turn: it isn't {T} (CR 302.6)" do
      game = board(battlefield: ["Springleaf Drum"], sick: ["Grizzly Bears"], hand: ["Lightning Bolt"])
      expect(mana_options(game, "Springleaf Drum").map { it[:tap] }.uniq).to eq([id(game, "Grizzly Bears")])
      expect(castable?(game, "Lightning Bolt")).to be(true)
    end

    it "can't be activated without an untapped creature, and doesn't tap lands or an opponent's creature" do
      game = board(battlefield: ["Springleaf Drum", "Island"], hand: ["Lightning Bolt"], their_battlefield: ["Grizzly Bears"])
      expect(mana_options(game, "Springleaf Drum")).to be_empty
      expect(castable?(game, "Lightning Bolt")).to be(false)
    end

    it "two Drums share one creature: only one mana (each permanent is tapped once)" do
      game = board(battlefield: ["Springleaf Drum", "Springleaf Drum", "Grizzly Bears"], hand: ["Grizzly Bears", "Lightning Bolt"])
      expect(castable?(game, "Lightning Bolt")).to be(true)
      expect(castable?(game, "Grizzly Bears")).to be(false)

      two = board(battlefield: ["Springleaf Drum", "Springleaf Drum", "Grizzly Bears", "Grizzly Bears"], hand: ["Grizzly Bears"])
      expect(castable?(two, "Grizzly Bears")).to be(true)
    end

    it "is offered while paying, and cancelling the cast untaps both permanents (CR 601.2g, 734.1)" do
      game = board(battlefield: ["Springleaf Drum", "Grizzly Bears"], hand: ["Lightning Bolt"], their_battlefield: ["Grizzly Bears"])
      game.submit(type: "cast", object: id(game, "Lightning Bolt", zone: :hand))
      game.submit(game.legal_options.find { it[:type] == "target" }) if game.pending_decision.kind == "choose_target"
      option = game.legal_options.find { it[:type] == "activate_mana" && it[:mana] == "{R}" }
      expect(option).to include(tap: id(game, "Grizzly Bears"))
      game.submit(option)
      expect(tapped?(game, "Grizzly Bears")).to be(true)
      game.submit(type: "cancel") while game.pending_decision.kind != "priority"
      expect([tapped?(game, "Springleaf Drum"), tapped?(game, "Grizzly Bears")]).to eq([false, false])
      expect(game.state.players[0].mana_pool[:R]).to eq(0)
    end

    it "while paying for a {T} ability, can't tap that ability's source for its cost (CR 602.2b)" do
      game = board(battlefield: ["Springleaf Drum", "Scrapheap Rummager", "Grizzly Bears"])
      game.submit(game.legal_options.find { it[:type] == "activate" && it[:object] == id(game, "Scrapheap Rummager") })
      helpers = game.legal_options.select { it[:type] == "activate_mana" }.map { it[:tap] }.uniq
      expect(helpers).to eq([id(game, "Grizzly Bears")])
    end

    it "rejects an activation naming a permanent it can't tap" do
      game = board(battlefield: ["Springleaf Drum", "Grizzly Bears", "Forest"])
      option = mana_options(game, "Springleaf Drum").first
      expect { game.submit(option.merge(tap: id(game, "Forest"))) }.to raise_error(Enjine::Error)
      expect { game.submit(option.except(:tap)) }.to raise_error(Enjine::Error)
      expect(tapped?(game, "Springleaf Drum")).to be(false)
    end
  end

  describe "Gene Pollinator" do
    it "taps itself and another permanent you control, an artifact or a land too (CR 602.2b)" do
      game = board(battlefield: ["Gene Pollinator", "Springleaf Drum", "Forest"])
      helpers = mana_options(game, "Gene Pollinator").map { it[:tap] }.uniq
      # The permanents that make no mana of their own are listed first.
      expect(helpers).to eq([id(game, "Springleaf Drum"), id(game, "Forest")])
      expect(helpers).not_to include(id(game, "Gene Pollinator")) # {T} taps it: it can't pay both (CR 601.2h)
    end

    it "can't use {T} while summoning sick (CR 302.6)" do
      game = board(sick: ["Gene Pollinator"], battlefield: ["Forest"], hand: ["Lightning Bolt"])
      expect(mana_options(game, "Gene Pollinator")).to be_empty
      expect(castable?(game, "Lightning Bolt")).to be(false)
    end

    it "with only a Forest, makes one mana of any color by tapping the Forest for its cost" do
      game = board(battlefield: ["Gene Pollinator", "Forest"], hand: ["Lightning Bolt", "Grizzly Bears"])
      expect(castable?(game, "Lightning Bolt")).to be(true)
      expect(castable?(game, "Grizzly Bears")).to be(false)
    end

    it "two Pollinators alone make one mana: one taps the other" do
      game = board(battlefield: ["Gene Pollinator", "Gene Pollinator"], hand: ["Lightning Bolt", "Grizzly Bears"])
      expect(castable?(game, "Lightning Bolt")).to be(true)
      expect(castable?(game, "Grizzly Bears")).to be(false)

      game.submit(mana_options(game, "Gene Pollinator").find { it[:mana] == "{U}" })
      expect(mana_options(game, "Gene Pollinator")).to be_empty
    end

    it "with a creature to tap, it adds a mana on top of the lands" do
      game = board(battlefield: ["Gene Pollinator", "Island", "Grizzly Bears"], hand: ["Grizzly Bears"])
      expect(castable?(game, "Grizzly Bears")).to be(true)
    end
  end

  it "a mana ability taps only one other permanent (count 1)" do
    bad = { "name" => "Spec Druid", "mana_cost" => "{G}", "types" => ["artifact"],
            "abilities" => [{ "mana" => { "cost" => [{ "tap_permanents" => { "count" => 3 } }], "produce" => "{G}{G}{G}" } }] }
    expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /only one other permanent/)
  end

  describe "Momo, Friendly Flier" do
    def cast(game, card, nth: 0, player: "alice")
      game.submit(type: "cast", object: id(game, card, zone: :hand, nth: nth, player: player))
      while game.pending_decision&.kind == "pay_cost"
        game.submit(game.legal_options.find { it[:type] == "pay_mana" } || game.legal_options.find { it[:type] == "activate_mana" })
      end
    end

    def resolve(game) = (game.submit(type: "pass") until game.state.stack.empty?)
    def pool(game, player = 0) = game.state.players[player].mana_pool.values.sum

    it "the first creature spell with flying you cast during your turn costs {1} less; the second doesn't (CR 601.2f)" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Hawk", "Spec Hawk"], mana: { W: 2 })
      expect(castable?(game, "Spec Hawk")).to be(true)
      cast(game, "Spec Hawk")
      expect(pool(game)).to eq(1)
      expect(castable?(game, "Spec Hawk")).to be(false) # {1}{W} now, with one mana left
    end

    it "the discount isn't used up by a creature without flying, nor by a Lemur, which pays full price" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Footsoldier", "Spec Lemur Glider", "Spec Hawk"],
                   mana: { W: 5 })
      cast(game, "Spec Footsoldier")
      resolve(game)
      cast(game, "Spec Lemur Glider")
      resolve(game)
      expect(pool(game)).to eq(1)
      expect(castable?(game, "Spec Hawk")).to be(true) # {W}
    end

    it "a changeling flyer is a Lemur spell (CR 702.73a): no discount" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Shapeshifter Flyer"], mana: { W: 1 })
      expect(castable?(game, "Spec Shapeshifter Flyer")).to be(false)
    end

    it "counts a flyer cast earlier this turn, before Momo was on the battlefield" do
      game = board(hand: ["Spec Hawk", "Momo, Friendly Flier", "Spec Hawk"], mana: { W: 4 })
      cast(game, "Spec Hawk")
      resolve(game)
      cast(game, "Momo, Friendly Flier")
      resolve(game)
      expect(pool(game)).to eq(1)
      expect(castable?(game, "Spec Hawk")).to be(false)
    end

    it "a cancelled cast doesn't count (CR 601.2i); one still on the stack does" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Flash Hawk", "Spec Flash Hawk"], mana: { W: 2 })
      game.submit(type: "cast", object: id(game, "Spec Flash Hawk", zone: :hand))
      game.submit(type: "cancel")
      cast(game, "Spec Flash Hawk")
      expect(pool(game)).to eq(1)
      expect(castable?(game, "Spec Flash Hawk")).to be(false)
    end

    it "gives no discount during an opponent's turn" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Flash Hawk"], mana: { W: 2 }, active: "bob")
      game.submit(type: "pass") # bob passes priority to alice
      cast(game, "Spec Flash Hawk")
      expect(pool(game)).to eq(0)
    end

    it "reads as the card does, and `first` must be each_turn or each_of_your_turns" do
      modifier = catalog.fetch("Momo, Friendly Flier").ability_instances.map(&:ability).find { it.kind == :cost_modifier }
      expect(modifier.to_s).to eq("the first non-Lemur creature spells with flying you cast during each of your turns cost {1} less")
      bad = { "name" => "Spec Bad", "mana_cost" => "{W}", "types" => ["enchantment"],
              "abilities" => [{ "cost_modifier" => { "reduce" => 1, "first" => "each_game" } }] }
      expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /first: must be one of/)
    end

    it "gets +1/+1 until end of turn when another creature with flying enters under your control" do
      game = board(battlefield: ["Momo, Friendly Flier"], hand: ["Spec Hawk"], mana: { W: 1 })
      cast(game, "Spec Hawk")
      resolve(game)
      resolve(game)
      expect(view_of(game, id(game, "Momo, Friendly Flier"))["power"]).to eq(2)
    end
  end

  describe "Torch the Tower" do
    def torch_board(battlefield: [], theirs: ["Grizzly Bears"], hand: ["Torch the Tower"], mana: { R: 1 }, loyalty: nil)
      build_game(catalog) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: mana) do
          hand(*hand)
          library "Mountain", count: 10
          battlefield.each { battlefield it }
        end
        player("bob") do
          library "Island", count: 10
          theirs.each { battlefield it, loyalty: (loyalty if it == "Vessa, Rally Captain") }
        end
      end
    end

    # Casts Torch the Tower at bob's `target`, bargaining with `bargain` (a card name) or not, and resolves it.
    def torch(game, target, bargain: nil)
      game.submit(type: "cast", object: id(game, "Torch the Tower", zone: :hand))
      if game.pending_decision.kind == "choose_kicker"
        game.submit(type: bargain ? "kick" : "no_kick")
      else
        expect(bargain).to be_nil
      end
      game.submit(type: "target", target: id(game, target, player: "bob"))
      game.submit(type: "cost", object: id(game, bargain)) if bargain
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      game.submit(type: "pass") until game.state.stack.empty? || game.pending_decision.kind != "priority"
      game
    end

    def zone_cards(game, player, zone)
      exiled = game.state.exile.select { game.state.object(it).owner == game.names.index(player) }
      ids = zone == :exile ? exiled : ids_in(game, player, zone)
      ids.map { game.state.object(it).card }
    end

    it "deals 2 damage, and the creature it kills is exiled instead of dying (CR 614.1a, 700.4)" do
      game = torch(torch_board, "Grizzly Bears")
      expect(zone_cards(game, "bob", :exile)).to eq(["grizzly_bears"])
      expect(zone_cards(game, "bob", :graveyard)).to be_empty
    end

    it "offers bargain only with an artifact, enchantment or token to sacrifice (CR 702.166a)" do
      game = torch_board(battlefield: ["Grizzly Bears"])
      game.submit(type: "cast", object: id(game, "Torch the Tower", zone: :hand))
      expect(game.legal_options).not_to include(type: "kick")
    end

    it "bargained: sacrifices an artifact, deals 3 damage instead and you scry 1 (CR 702.166b, 702.166c)" do
      game = torch_board(battlefield: ["Spec Trinket"], theirs: ["Hill Giant"])
      game = torch(game, "Hill Giant", bargain: "Spec Trinket")
      expect(zone_cards(game, "alice", :graveyard)).to include("spec_trinket")
      expect(game.pending_decision.kind).to eq("effect_choice") # scry 1
      game.submit(game.legal_options.first) until game.pending_decision.kind == "priority"
      game.submit(type: "pass") until game.state.stack.empty?
      expect(zone_cards(game, "bob", :exile)).to eq(["hill_giant"])
    end

    it "unbargained, 2 damage doesn't kill a 3/3, but if it dies later this turn it is exiled" do
      game = torch(torch_board(theirs: ["Hill Giant"], hand: ["Torch the Tower", "Spec Murder"], mana: { R: 1, B: 1 }), "Hill Giant")
      expect(zone_cards(game, "bob", :exile)).to be_empty
      game.submit(type: "cast", object: id(game, "Spec Murder", zone: :hand))
      game.submit(type: "target", target: id(game, "Hill Giant", player: "bob")) if game.pending_decision.kind == "choose_target"
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      game.submit(type: "pass") until game.state.stack.empty?
      expect(zone_cards(game, "bob", :exile)).to eq(["hill_giant"])
    end

    it "a creature whose damage was prevented isn't dealt damage by it: it dies normally later (CR 615)" do
      game = torch_board(theirs: ["Grizzly Bears", "Spec Shield"], hand: ["Torch the Tower", "Spec Murder"], mana: { R: 1, B: 1 })
      game = torch(game, "Grizzly Bears")
      game.submit(type: "cast", object: id(game, "Spec Murder", zone: :hand))
      game.submit(type: "target", target: id(game, "Grizzly Bears", player: "bob")) if game.pending_decision.kind == "choose_target"
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      game.submit(type: "pass") until game.state.stack.empty?
      expect(zone_cards(game, "bob", :graveyard)).to include("grizzly_bears")
      expect(zone_cards(game, "bob", :exile)).to be_empty
    end

    it "a planeswalker it kills is exiled instead" do
      game = torch(torch_board(theirs: ["Vessa, Rally Captain"], loyalty: 2), "Vessa, Rally Captain")
      expect(zone_cards(game, "bob", :exile)).to eq(["vessa_rally_captain"])
    end

    it "reads as bargain, and a non-bargain cast_with is still rejected" do
      expect(catalog.fetch("Torch the Tower").ability_instances.first.ability.to_s).to eq("Bargain")
      bad = { "name" => "Spec Bad", "mana_cost" => "{R}", "types" => ["instant"],
              "abilities" => ["bargain", { "spell" => { "effects" => [{ "scry" => { "amount" => 1,
                                                                                    "if" => { "cast_with" => "barter" } } }] } }] }
      expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /cast_with: must be one of/)
    end
  end
end
