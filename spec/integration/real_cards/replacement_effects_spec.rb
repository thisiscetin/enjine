# frozen_string_literal: true

# Real cards whose text is a replacement effect (spec/fixtures/cards/real/replacement_effects.json), written by
# hand in the card DSL: Quantum Riddler's conditional "draw that many plus one" (CR 614.11, 121.2) and No More
# Lies's "counter unless its controller pays; if countered this way, exile it instead" (CR 701.6a, 614.1a).
# Spec Study (a "draw N" sorcery) stands in for any draw instruction; basic lands come from the other files.
RSpec.describe "Real cards: replacement effects" do
  let(:study) do
    { "name" => "Spec Study", "mana_cost" => "{U}", "types" => ["sorcery"],
      "abilities" => [{ "spell" => { "effects" => [{ "draw" => { "amount" => 2 } }] } }] }
  end
  let(:big_study) do
    { "name" => "Spec Long Study", "mana_cost" => "{U}", "types" => ["sorcery"],
      "abilities" => [{ "spell" => { "effects" => [{ "draw" => { "amount" => 1 } }] } }] }
  end
  # Unconditional "that many plus one", so applying it per card (draw 2 -> 4) and per instruction (-> 3) differ.
  let(:plenty) do
    { "name" => "Spec Font of Plenty", "mana_cost" => "{2}", "types" => ["artifact"],
      "abilities" => [{ "draw_replacement" => { "plus" => 1 } }] }
  end
  let(:dissipate) do
    { "name" => "Spec Dissipate", "mana_cost" => "{U}", "types" => ["instant"],
      "abilities" => [{ "spell" => { "targets" => ["spell"],
                                     "effects" => [{ "counter" => { "to" => { "target" => 0 }, "exile_instead" => true } }] } }] }
  end
  let(:catalog) { Enjine::Catalog.from_definitions(CardFixtures.real_cards + [study, big_study, plenty, dissipate]) }

  def board(hand: [], battlefield: [], their_hand: [], mana: {}, their_mana: {}, step: :precombat_main, lands: [])
    build_game(catalog) do
      turn 3, active: "alice", step: step
      player("alice", mana_pool: mana) do
        hand(*hand) unless hand.empty?
        library "Island", count: 12
        battlefield.each { battlefield it }
        lands.each { battlefield it }
      end
      player("bob", mana_pool: their_mana) do
        hand(*their_hand) unless their_hand.empty?
        library "Island", count: 12
      end
    end
  end

  def hand_size(game, player = "alice") = ids_in(game, player, :hand).size

  def pay_all(game)
    while game.pending_decision&.kind == "pay_cost"
      game.submit(game.legal_options.find { it[:type] == "pay_mana" } || game.legal_options.find { it[:type] == "activate_mana" })
    end
  end

  def cast(game, card, player: "alice")
    id = ids_in(game, player, :hand).find { game.state.object(it).card == catalog.fetch(card).id }
    game.submit(type: "cast", object: id)
    pay_all(game)
    id
  end

  # Casts `card` and passes until the stack is empty.
  def cast_and_resolve(game, card)
    cast(game, card)
    game.submit(type: "pass") until game.state.stack.empty? && game.pending_decision.kind == "priority"
    game
  end

  describe "Quantum Riddler" do
    it "with two or more cards in hand, a draw isn't replaced (CR 604.2, 614.11)" do
      game = cast_and_resolve(board(hand: ["Spec Study", "Island", "Island"], battlefield: ["Quantum Riddler"],
                                    mana: { U: 1 }), "Spec Study")
      expect(hand_size(game)).to eq(4)
    end

    it "with one card in hand, drawing two cards draws three: it applies once to the instruction (CR 121.2, 614.5)" do
      game = cast_and_resolve(board(hand: ["Spec Study", "Island"], battlefield: ["Quantum Riddler"], mana: { U: 1 }),
                              "Spec Study")
      expect(hand_size(game)).to eq(4)
    end

    it "with no cards in hand, drawing one card draws two" do
      game = cast_and_resolve(board(hand: ["Spec Long Study"], battlefield: ["Quantum Riddler"], mana: { U: 1 }),
                              "Spec Long Study")
      expect(hand_size(game)).to eq(2)
    end

    it "the draw step's draw is a draw too (CR 504.1)" do
      game = board(battlefield: ["Quantum Riddler"], step: :upkeep)
      pass_both(game)
      expect(game.step).to eq(:draw)
      expect(hand_size(game)).to eq(2)
    end

    it "its own enters trigger draws two with an empty hand" do
      game = cast_and_resolve(board(hand: ["Quantum Riddler"], mana: { U: 5 }), "Quantum Riddler")
      expect(game.state.battlefield.map { game.state.object(it).card }).to include("quantum_riddler")
      expect(hand_size(game)).to eq(2)
    end

    it "doesn't apply to an opponent's draws: Bob draws one card with an empty hand" do
      game = skip_to(board(battlefield: ["Quantum Riddler"]), :draw, turn: 4)
      expect(game.state.active).to eq(1)
      expect(hand_size(game, "bob")).to eq(1)
    end

    it "is cast for its warp cost and draws two on entering (CR 702.185)" do
      game = board(hand: ["Quantum Riddler"], mana: { U: 2 })
      warp = game.legal_options.find { it[:type] == "cast" && it[:via] } or raise "no warp: #{game.legal_options}"
      game.submit(warp)
      pay_all(game)
      game.submit(type: "pass") until game.state.stack.empty? && game.pending_decision.kind == "priority"
      expect(hand_size(game)).to eq(2)
      riddler = game.state.battlefield.find { game.state.object(it).card == "quantum_riddler" }
      expect(game.state.object(riddler).memory).to include("cast_with" => "warp")
    end

    it "adds before a per-card 'draw two instead' doubles each card (CR 616.1): one draw becomes four" do
      game = cast_and_resolve(board(hand: ["Spec Long Study"], battlefield: ["Quantum Riddler", "Mr. Spock, Science Officer"],
                                    mana: { U: 1 }), "Spec Long Study")
      expect(hand_size(game)).to eq(4)
    end

    it "with two or more cards in hand only the per-card replacement applies" do
      game = cast_and_resolve(board(hand: ["Spec Long Study", "Island", "Island"],
                                    battlefield: ["Quantum Riddler", "Mr. Spock, Science Officer"], mana: { U: 1 }),
                              "Spec Long Study")
      expect(hand_size(game)).to eq(4)
    end
  end

  describe "draw_replacement plus, unconditional" do
    it "applies once to a multi-card draw: drawing two cards draws three, not four (CR 121.2, 614.5)" do
      game = cast_and_resolve(board(hand: ["Spec Study", "Island", "Island", "Island"], battlefield: ["Spec Font of Plenty"],
                                    mana: { U: 1 }), "Spec Study")
      expect(hand_size(game)).to eq(6)
    end

    it "two of them each add one; a draw of zero cards is no draw" do
      game = cast_and_resolve(board(hand: ["Spec Long Study"], battlefield: ["Spec Font of Plenty", "Spec Font of Plenty"],
                                    mana: { U: 1 }), "Spec Long Study")
      expect(hand_size(game)).to eq(3)
      engine = game.instance_variable_get(:@engine)
      expect { engine.draw_cards!(0, 0) }.not_to(change { hand_size(game) })
    end
  end

  describe "counter with exile_instead" do
    it "exiles the countered spell instead of putting it into its owner's graveyard (CR 701.6a, 614.1a)" do
      game = board(hand: ["Spec Study"], mana: { U: 1 }, their_hand: ["Spec Dissipate"], their_mana: { U: 1 })
      cast(game, "Spec Study")
      study_id = game.state.stack.first
      game.submit(type: "pass")
      cast(game, "Spec Dissipate", player: "bob")
      game.submit(type: "target", target: study_id) if game.pending_decision.kind == "choose_target"
      pay_all(game)
      pass_both(game)
      expect(game.state.players[0].graveyard).to be_empty
      expect(game.state.exile.map { game.state.object(it).card }).to eq(["spec_study"])
    end
  end

  describe "No More Lies" do
    # Alice casts Spec Study; Bob responds with No More Lies; both pass, so it resolves and Alice decides.
    def countered_board(lands: 0)
      game = board(hand: ["Spec Study"], mana: { U: 1 }, their_hand: ["No More Lies"], their_mana: { W: 1, U: 1 },
                   lands: ["Island"] * lands)
      cast(game, "Spec Study")
      study_id = game.state.stack.first
      game.submit(type: "pass")
      cast(game, "No More Lies", player: "bob")
      game.submit(type: "target", target: study_id) if game.pending_decision.kind == "choose_target"
      pay_all(game)
      pass_both(game)
      [game, study_id]
    end

    it "if the controller doesn't pay, the spell is countered and exiled, not put into the graveyard (CR 701.6a, 614.1a)" do
      game, = countered_board
      expect(game.pending_decision).to have_attributes(kind: "effect_choice", player: "alice")
      expect(game.legal_options).to eq([{ type: "decline" }]) # no mana: paying isn't offered (CR 118.3)
      game.submit(type: "decline")
      alice = game.state.players[0]
      expect(alice.graveyard).to be_empty
      expect(game.state.exile.map { game.state.object(it).card }).to eq(["spec_study"])
      expect(game.state.players[1].graveyard.map { game.state.object(it).card }).to eq(["no_more_lies"])
      expect(hand_size(game)).to eq(0)
    end

    it "declining with the mana available still exiles it" do
      game, = countered_board(lands: 3)
      expect(game.legal_options).to eq([{ type: "pay" }, { type: "decline" }])
      game.submit(type: "decline")
      expect(game.state.exile.map { game.state.object(it).card }).to eq(["spec_study"])
    end

    it "if the controller pays {3}, nothing is exiled and the spell resolves (CR 118.12a)" do
      game, study_id = countered_board(lands: 3)
      game.submit(type: "pay")
      pay_all(game)
      expect(game.state.stack).to eq([study_id])
      pass_both(game)
      alice = game.state.players[0]
      expect(game.state.exile).to be_empty
      expect(alice.graveyard.map { game.state.object(it).card }).to eq(["spec_study"])
      expect(hand_size(game)).to eq(2)
    end
  end
end
