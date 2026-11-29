# frozen_string_literal: true

# Bugs and gaps found by scripting cards against 0.6.1: costs that remove counters from a permanent and sacrifice it
# (CR 601.2h, 602.2b), X in delayed triggers (CR 107.3n), monocolored filters (CR 105.2), counters in mana abilities
# (CR 605), copy exceptions that replace types (CR 707.9b, 205.1a), colorless hybrid symbols (CR 107.4e) and who scries.
RSpec.describe "Scripting gaps of 0.6 (CR 601.2h, 107.3n, 105.2, 605.1a, 707.9b, 107.4e, 701.22a)" do
  def draw_one = [{ "draw" => { "amount" => 1 } }]

  def expedition(name, cost)
    { "name" => name, "types" => ["enchantment"], "mana_cost" => "{1}{G}",
      "abilities" => [{ "activated" => { "cost" => cost, "effects" => draw_one } }] }
  end

  describe "a cost that removes counters from its permanent and sacrifices it (CR 601.2h, 602.2b)" do
    remove = { "remove_counters" => { "count" => 3, "counter" => "quest", "self" => true } }
    [["remove first", [remove, "sacrifice"]], ["sacrifice first", ["sacrifice", remove]],
     ["tap, remove, sacrifice", ["tap", remove, "sacrifice"]]].each do |label, cost|
      it "pays both, whatever order they are listed in (#{label})" do
        game = build_game(catalog_with(expedition("Spec Quest Expedition", cost))) do
          turn 3, active: "alice", step: :precombat_main
          player("alice") do
            battlefield "Spec Quest Expedition", counters: { "quest" => 3 }
            library "Forest", count: 3
          end
          player("bob")
        end
        source = obj_id(game, "Spec Quest Expedition")
        game.submit(type: "activate", object: source, ability: "printed:0")
        3.times { game.submit(game.legal_options.find { it[:type] == "cost" }) }
        removed = game.history.flat_map(&:events).grep(Enjine::Events::CountersChanged)
        expect(removed.map(&:to)).to eq([2, 1, 0])
        expect(ids_in(game, "alice", :graveyard).size).to eq(1)
        expect(game.state.stack.size).to eq(1)
        pass_both(game)
        expect(game.state.players[0].hand.size).to eq(1)
      end
    end

    it "pays a `pay` effect's costs with the leaving cost last (CR 601.2h)" do
      payer = { "name" => "Spec Pay Shrine", "types" => ["enchantment"], "mana_cost" => "{1}",
                "abilities" => [{ "activated" => { "cost" => [{ "mana" => "{0}" }], "effects" => [
                  { "pay" => { "cost" => ["sacrifice", { "remove_counters" => { "count" => 1, "self" => true } }],
                               "then" => draw_one } }
                ] } }] }
      game = build_game(catalog_with(payer)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice") do
          battlefield "Spec Pay Shrine", counters: { "charge" => 1 }
          library "Forest", count: 3
        end
        player("bob")
      end
      game.submit(type: "activate", object: obj_id(game, "Spec Pay Shrine"), ability: "printed:0")
      pass_both(game)
      game.submit(type: "pay")
      game.submit(game.legal_options.first) # the charge counter
      changes = game.history.flat_map(&:events).grep(Enjine::Events::CountersChanged)
      expect(changes.map(&:to)).to eq([0])
      expect(ids_in(game, "alice", :graveyard).size).to eq(1)
      expect(game.state.players[0].hand.size).to eq(1)
    end
  end

  describe "X in a delayed or reflexive trigger a spell creates (CR 107.3n, 603.12)" do
    def x_spell(name, effect)
      { "name" => name, "types" => ["sorcery"], "mana_cost" => "{X}{R}", "abilities" => [{ "spell" => { "effects" => [effect] } }] }
    end

    def x_board(card)
      build_game(catalog_with(card)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: { R: 4 }) do
          hand card["name"]
          library "Forest", count: 3
        end
        player("bob")
      end
    end

    def cast_with_x(game, name, value)
      game.submit(type: "cast", object: obj_id(game, name, zone: :hand, player: "alice"))
      game.submit(type: "x", value: value)
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
    end

    it "a delayed trigger uses the creating spell's X" do
      delayed = { "delayed_trigger" => { "when" => { "step_begins" => { "step" => "end", "whose" => "each" } },
                                         "effects" => [{ "gain_life" => { "amount" => "x" } }] } }
      game = x_board(x_spell("Spec Thunder Promise", delayed))
      cast_with_x(game, "Spec Thunder Promise", 3)
      expect(game.state.delayed_triggers.first["x"]).to eq(3)
      skip_to(game, :end)
      pass_both(game)
      expect(game.state.players[0].life).to eq(23)
    end

    it "a reflexive trigger uses the creating spell's X" do
      reflexive = { "reflexive_trigger" => { "effects" => [{ "gain_life" => { "amount" => "x" } }] } }
      game = x_board(x_spell("Spec Echo Promise", reflexive))
      cast_with_x(game, "Spec Echo Promise", 2)
      pass_both(game)
      expect(game.state.players[0].life).to eq(22)
    end
  end

  describe "monocolored, multicolored and colorless filters (CR 105.2a-c)" do
    let(:verse) do
      { "name" => "Spec Verse", "types" => ["instant"], "mana_cost" => "{W}",
        "abilities" => [{ "spell" => { "targets" => [{ "permanent" => { "not" => ["land"], "color_count" => { "equal" => 1 } } }],
                                       "effects" => [{ "exile" => { "to" => { "target" => 0 } } }] } }] }
    end
    let(:war) do
      { "name" => "Spec War", "types" => ["sorcery"], "mana_cost" => "{W}",
        "abilities" => [{ "spell" => { "effects" => [{ "exile" => {
          "to" => { "each" => { "permanent" => { "color_count" => { "at_least" => 2 } } } }
        } }] } }] }
    end
    let(:gold) { { "name" => "Spec Gold Bear", "types" => ["creature"], "mana_cost" => "{G}{W}", "power" => 2, "toughness" => 2 } }
    let(:relic) { { "name" => "Spec Gray Relic", "types" => ["artifact"], "mana_cost" => "{1}" } }

    def colors_board(spell)
      build_game(catalog_with(verse, war, gold, relic)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: { W: 1 }) { hand spell }
        player("bob") { battlefield "Grizzly Bears", "Spec Gold Bear", "Spec Gray Relic" }
      end
    end

    it "targets only monocolored permanents" do
      game = colors_board("Spec Verse")
      game.submit(type: "cast", object: obj_id(game, "Spec Verse", zone: :hand, player: "alice"))
      targets = game.legal_options.filter_map { it[:target] }
      expect(targets).to eq([obj_id(game, "Grizzly Bears")])
      expect(game.catalog.fetch("spec_verse").abilities.first.targets.first.to_s).to include("number of colors equal to 1")
    end

    it "affects each multicolored permanent" do
      game = colors_board("Spec War")
      gold_id = obj_id(game, "Spec Gold Bear")
      game.submit(type: "cast", object: obj_id(game, "Spec War", zone: :hand, player: "alice"))
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
      expect(game.state.battlefield).not_to include(gold_id)
      expect(game.state.battlefield.size).to eq(2)
    end

    it "rejects bounds that aren't integers from 0 to 5" do
      bad = verse.merge("name" => "Spec Bad Verse", "abilities" => [{ "spell" => {
                          "targets" => [{ "permanent" => { "color_count" => { "equal" => "x" } } }], "effects" => draw_one
                        } }])
      expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /color_count/)
    end
  end

  describe "mana abilities that remove counters from their source or put counters on it (CR 605.1a, 605.3a)" do
    let(:prism) do
      { "name" => "Spec Charge Prism", "types" => ["artifact"], "mana_cost" => "{2}",
        "abilities" => [{ "mana" => { "cost" => [{ "remove_counters" => { "count" => 1, "counter" => "charge", "self" => true } }],
                                      "color" => "any_one" } }] }
    end
    let(:stadium) do
      { "name" => "Spec Point Stadium", "types" => ["artifact"], "mana_cost" => "{3}",
        "abilities" => [{ "mana" => { "cost" => ["tap"], "produce" => "{C}", "add_counters" => { "counter" => "point" } } }] }
    end
    let(:ogre) { { "name" => "Spec Two Ogre", "types" => ["creature"], "mana_cost" => "{1}{R}", "power" => 2, "toughness" => 2 } }

    def mana_board(*permanents, charge: 2)
      build_game(catalog_with(prism, stadium, ogre)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice") do
          permanents.each { battlefield it, counters: (it == "Spec Charge Prism" ? { "charge" => charge } : {}) }
          hand "Spec Two Ogre"
        end
        player("bob")
      end
    end

    it "removes a counter each activation, and counts each counter as mana for affordability" do
      game = mana_board("Spec Charge Prism")
      prism_id = obj_id(game, "Spec Charge Prism")
      cast = game.legal_options.find { it[:type] == "cast" }
      expect(cast).not_to be_nil # two charge counters pay {1}{R}
      game.submit(type: "activate_mana", object: prism_id, ability: "printed:0", mana: "{R}")
      game.submit(type: "activate_mana", object: prism_id, ability: "printed:0", mana: "{G}")
      expect(game.state.object(prism_id).counters["charge"]).to eq(0)
      expect(game.state.players[0].mana_pool.values_at(:R, :G)).to eq([1, 1])
      expect(game.legal_options).not_to include(a_hash_including(type: "activate_mana"))
    end

    it "pays a spell with two activations while paying (the payment is irreversible after the first)" do
      game = mana_board("Spec Charge Prism")
      prism_id = obj_id(game, "Spec Charge Prism")
      game.submit(type: "cast", object: obj_id(game, "Spec Two Ogre", zone: :hand, player: "alice"))
      game.submit(type: "activate_mana", object: prism_id, ability: "printed:0", mana: "{R}")
      game.submit(game.legal_options.find { it[:type] == "pay_mana" })
      expect(option_types(game)).not_to include("cancel")
      game.submit(type: "activate_mana", object: prism_id, ability: "printed:0", mana: "{G}")
      game.submit(game.legal_options.find { it[:type] == "pay_mana" })
      expect(game.state.stack.size).to eq(1)
      expect(game.state.object(prism_id).counters["charge"]).to eq(0)
    end

    it "with one counter left, a two-mana spell isn't affordable" do
      game = mana_board("Spec Charge Prism", charge: 1)
      expect(option_types(game)).not_to include("cast")
    end

    it "puts a counter on its source; activated while paying, the payment can't be cancelled any more" do
      game = mana_board("Spec Point Stadium", "Mountain")
      stadium_id = obj_id(game, "Spec Point Stadium")
      game.submit(type: "cast", object: obj_id(game, "Spec Two Ogre", zone: :hand, player: "alice"))
      game.submit(type: "activate_mana", object: stadium_id, ability: "printed:0")
      expect(game.state.object(stadium_id).counters["point"]).to eq(1)
      expect(option_types(game)).not_to include("cancel")
      expect(game.catalog.fetch("spec_point_stadium").abilities.first.to_s).to include("point counter")
    end

    it "still rejects counter costs that need a choice, and malformed add_counters" do
      chooser = prism.merge("name" => "Spec Chooser Prism", "abilities" => [{ "mana" => {
                              "cost" => [{ "remove_counters" => { "count" => 1, "self" => true } }], "produce" => "{C}"
                            } }])
      expect { Enjine::CardDefinition.from_h(chooser) }.to raise_error(Enjine::InvalidCardDefinition, /can't need a choice/)
      bad = stadium.merge("name" => "Spec Bad Stadium", "abilities" => [{ "mana" => {
                            "cost" => ["tap"], "produce" => "{C}", "add_counters" => { "counter" => "point", "amount" => 0 }
                          } }])
      expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /add_counters/)
    end
  end

  describe "copy exceptions that set types instead of adding them (CR 707.9b, 205.1a, 205.1b)" do
    def copier(name, except)
      { "name" => name, "types" => ["sorcery"], "mana_cost" => "{U}",
        "abilities" => [{ "spell" => { "targets" => ["creature"],
                                       "effects" => [{ "create_token_copy" => { "of" => { "target" => 0 }, "except" => except } }] } }] }
    end

    let(:dna) do
      copier("Spec Dino Splice", { "types" => ["creature"], "subtypes" => ["dinosaur"], "power" => 6, "toughness" => 6,
                                   "replace" => %w[types subtypes] })
    end
    let(:added) { copier("Spec Bird Splice", { "types" => ["artifact"], "subtypes" => ["bird"] }) }
    let(:golem) do
      { "name" => "Spec Bear Golem", "types" => %w[artifact creature], "subtypes" => %w[bear golem], "mana_cost" => "{2}",
        "power" => 2, "toughness" => 2 }
    end

    def copy_of(spell)
      game = build_game(catalog_with(dna, added, golem)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: { U: 1 }) do
          hand spell
          battlefield "Spec Bear Golem"
        end
        player("bob")
      end
      original = obj_id(game, "Spec Bear Golem")
      game.submit(type: "cast", object: obj_id(game, spell, zone: :hand, player: "alice"))
      game.submit(game.legal_options.find { it[:target] == original })
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
      token = game.state.battlefield.find { it != original }
      [game, token]
    end

    it "replace: the listed types and subtypes are set (\"except it's a 6/6 Dinosaur creature\")" do
      game, token = copy_of("Spec Dino Splice")
      chars = game.instance_variable_get(:@engine).chars(token)
      expect([chars.types, chars.subtypes, chars.power]).to eq([[:creature], [:dinosaur], 6])
      expect(game.catalog.fetch("spec_dino_splice").abilities.first.effects.first.to_s).to include("only subtypes dinosaur")
    end

    it "without replace they are added (\"in addition to its other types\")" do
      game, token = copy_of("Spec Bird Splice")
      chars = game.instance_variable_get(:@engine).chars(token)
      expect([chars.types.sort, chars.subtypes.sort]).to eq([%i[artifact creature], %i[bear bird golem]])
    end

    it "a later copy effect's replace beats earlier additions; later additions add to a replaced list" do
      merged = Enjine::Engine::Copies.merge_except({ "subtypes" => ["bird"] }, { "subtypes" => ["dinosaur"], "replace" => ["subtypes"] })
      expect(merged).to eq("subtypes" => ["dinosaur"], "replace" => ["subtypes"])
      again = Enjine::Engine::Copies.merge_except(merged, { "subtypes" => ["bird"] })
      expect(again).to eq("subtypes" => %w[dinosaur bird], "replace" => ["subtypes"])
    end

    it "rejects a replace naming a list the exceptions don't give" do
      bad = copier("Spec Bad Splice", { "types" => ["creature"], "replace" => ["subtypes"] })
      expect { Enjine::CardDefinition.from_h(bad) }.to raise_error(Enjine::InvalidCardDefinition, /replace/)
    end
  end

  describe "colorless hybrid mana symbols such as {C/W} (CR 107.4, 107.4e, 202.2d, 202.3f)" do
    let(:sentinel) do
      { "name" => "Spec Void Sentinel", "types" => ["creature"], "mana_cost" => "{1}{C/W}", "power" => 2, "toughness" => 2 }
    end

    it "is white, has mana value 2 and keeps its printed form" do
      defn = Enjine::CardDefinition.from_h(sentinel)
      expect([defn.colors, defn.mana_cost.mana_value, defn.mana_cost.to_s]).to eq([[:W], 2, "{1}{C/W}"])
      expect(Enjine::Mana.parse_cost("{C/U}{C/B}{C/R}{C/G}", []).colors).to eq(%i[U B R G])
      expect(Enjine::ColorIdentity.of(defn)).to eq([:W])
    end

    [[{ C: 2 }, "colorless"], [{ W: 1, C: 1 }, "white"]].each do |pool, label|
      it "can be paid with #{label} mana" do
        game = build_game(catalog_with(sentinel)) do
          turn 3, active: "alice", step: :precombat_main
          player("alice", mana_pool: pool) { hand "Spec Void Sentinel" }
          player("bob")
        end
        game.submit(type: "cast", object: obj_id(game, "Spec Void Sentinel", zone: :hand, player: "alice"))
        game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
        expect(game.state.stack.size).to eq(1)
        expect(game.state.players[0].mana_pool.values.sum).to eq(0)
      end
    end

    it "can't be paid with another color" do
      game = build_game(catalog_with(sentinel)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: { R: 2 }) { hand "Spec Void Sentinel" }
        player("bob")
      end
      expect(option_types(game)).not_to include("cast")
    end

    it "still rejects {C/C} and Phyrexian symbols" do
      errors = []
      Enjine::Mana.parse_cost("{C/C}{W/P}", errors)
      expect(errors.size).to eq(2)
    end
  end

  describe "who scries or surveils: the `to` selector (CR 701.22a, 701.25a, 101.4)" do
    def seer(name, effect, targets = [])
      { "name" => name, "types" => ["sorcery"], "mana_cost" => "{U}",
        "abilities" => [{ "spell" => { "targets" => targets, "effects" => [effect] } }] }
    end

    let(:command) { seer("Spec Command Scry", { "scry" => { "amount" => 1, "to" => { "target" => 0 } } }, ["player"]) }
    let(:all_see) { seer("Spec All Surveil", { "surveil" => { "amount" => 1, "to" => { "each" => "player" } } }) }
    let(:never) { seer("Spec Never Scry", { "scry" => { "amount" => 1, "if" => { "life" => "you", "at_most" => 5 } } }) }

    def seer_board(spell)
      build_game(catalog_with(command, all_see, never)) do
        turn 3, active: "alice", step: :precombat_main
        player("alice", mana_pool: { U: 1 }) do
          hand spell
          library "Forest", "Mountain"
        end
        player("bob") { library "Island", "Swamp" }
      end
    end

    def cast_it(game, spell, target: nil)
      game.submit(type: "cast", object: obj_id(game, spell, zone: :hand, player: "alice"))
      game.submit(game.legal_options.find { it[:target] == target }) if target
      game.submit(game.legal_options.find { it[:type] == "pay_mana" }) while game.pending_decision.kind == "pay_cost"
      pass_both(game)
    end

    it "target player scries: the target looks at their own library and decides" do
      game = seer_board("Spec Command Scry")
      cast_it(game, "Spec Command Scry", target: "player:bob")
      decision = game.pending_decision
      top = game.state.players[1].library.first
      expect([decision.player, decision.options.map { it[:object] }.uniq]).to eq(["bob", [top]])
      game.submit(type: "bottom", object: top)
      expect(game.state.players[1].library.last).to eq(top)
    end

    it "each player surveils, in APNAP order" do
      game = seer_board("Spec All Surveil")
      cast_it(game, "Spec All Surveil")
      expect(game.pending_decision.player).to eq("alice")
      game.submit(game.legal_options.find { it[:type] == "graveyard" })
      expect(game.pending_decision.player).to eq("bob")
      game.submit(game.legal_options.find { it[:type] == "graveyard" })
      expect([ids_in(game, "alice", :graveyard).size, ids_in(game, "bob", :graveyard).size]).to eq([2, 1]) # + the spell
    end

    it "doesn't scry when its `if` is false (CR 608.2c)" do
      game = seer_board("Spec Never Scry")
      cast_it(game, "Spec Never Scry")
      expect(game.pending_decision.kind).to eq("priority")
      expect(game.state.stack).to be_empty
    end
  end
end
