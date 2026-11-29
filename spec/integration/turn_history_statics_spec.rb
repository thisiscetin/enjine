# frozen_string_literal: true

# A static ability whose condition reads this turn's history ("as long as a land entered the battlefield under your
# control this turn") applies the moment the history changes (CR 604.2, 611.3a): recording a permanent entering reads
# its characteristics, and the layer pass that read runs must not be kept once the entry is in (CR 613.4c).
RSpec.describe "Statics whose condition reads this turn's history (CR 604.2, 611.3a, 613.4c)" do
  def creature(name, power, toughness, extra = {})
    { "name" => name, "mana_cost" => "{1}", "types" => ["creature"], "power" => power, "toughness" => toughness }.merge(extra)
  end

  def yours(kind, each, at_least: 1) = { "amount" => { kind => { "each" => each, "controller" => "you" } }, "at_least" => at_least }

  def pump(condition, power, toughness, affects: "self")
    { "abilities" => [{ "static" => { "affects" => affects, "if" => condition,
                                      "pump" => { "power" => power, "toughness" => toughness } } }] }
  end

  let(:cards) do
    [
      creature("Landfall Brute", 5, 6, pump(yours("entered_this_turn", "land"), 1, 0,
                                            affects: { "each" => "creature", "controller" => "you" })),
      creature("Ward Mouse", 3, 1, pump(yours("entered_this_turn", "creature"), 0, 2)),
      creature("Party Guide", 2, 3, pump(yours("entered_this_turn", { "permanent" => { "not" => ["land"] } }, at_least: 2), 1, 0)),
      creature("Raid Captain", 2, 2, pump(yours("attackers_this_turn", "creature"), 1, 1))
    ]
  end
  let(:catalog) { catalog_with(*cards) }

  def engine_of(game) = game.instance_variable_get(:@engine)
  def pt(game, card) = engine_of(game).power_toughness(engine_of(game).object(obj_id(game, card)))

  def monitor_findings(game)
    monitor = Enjine::RulesMonitor.new(game)
    monitor.check!(Enjine::HistoryEntry.new(seq: 0, turn: 3, step: "x", player: nil, kind: nil, option: nil, events: []))
  end

  def board(alice:, hand: [], step: :precombat_main)
    build_game(catalog) do
      turn 3, active: "alice", step: step
      player("alice") do
        alice.each { battlefield it }
        hand(*hand) unless hand.empty?
        library "Forest", count: 5
      end
      player("bob") { library "Forest", count: 5 }
    end
  end

  it "'as long as a land entered under your control this turn' applies as the land is played (CR 305.1, 604.2)" do
    game = board(alice: ["Landfall Brute"], hand: ["Forest"])
    expect(pt(game, "Landfall Brute")).to eq([5, 6])
    game.submit(game.legal_options.find { it[:type] == "play_land" })
    expect(pt(game, "Landfall Brute")).to eq([6, 6])
    expect(monitor_findings(game)).to be_empty
  end

  it "'as long as a creature entered under your control this turn' applies as the creature enters, itself included (CR 604.2)" do
    game = board(alice: %w[Forest Forest], hand: ["Grizzly Bears", "Ward Mouse"])
    engine = engine_of(game)
    engine.move!(ids_in(game, "alice", :hand).find { game.state.object(it).card == "ward_mouse" }, :battlefield, reason: "test")
    expect(pt(game, "Ward Mouse")).to eq([3, 3]) # it entered this turn itself
    expect(monitor_findings(game)).to be_empty

    game = board(alice: ["Ward Mouse", "Forest", "Forest"], hand: ["Grizzly Bears"])
    expect(pt(game, "Ward Mouse")).to eq([3, 1])
    game.submit(type: "cast", object: ids_in(game, "alice", :hand).first)
    game.state.battlefield.select { game.state.object(it).card == "forest" }.each do |land|
      game.submit(type: "activate_mana", object: land, ability: mana_ref(game, land))
      game.submit(game.legal_options.find { it[:type] == "pay_mana" })
    end
    pass_both(game)
    expect(pt(game, "Ward Mouse")).to eq([3, 3])
    expect(monitor_findings(game)).to be_empty
  end

  it "celebration: two or more nonland permanents entered under your control this turn (CR 604.2)" do
    game = board(alice: ["Party Guide"], hand: ["Grizzly Bears", "Hill Giant", "Forest"])
    engine = engine_of(game)
    card = ->(name) { ids_in(game, "alice", :hand).find { game.state.object(it).card == name } }
    engine.move!(card.call("forest"), :battlefield, reason: "test") # a land doesn't count
    engine.move!(card.call("grizzly_bears"), :battlefield, reason: "test")
    expect(pt(game, "Party Guide")).to eq([2, 3])
    engine.move!(card.call("hill_giant"), :battlefield, reason: "test")
    expect(pt(game, "Party Guide")).to eq([3, 3])
    expect(monitor_findings(game)).to be_empty
  end

  it "'as long as you attacked with a creature this turn' applies as the attacker is declared, mid-declaration (CR 508.1, 604.2)" do
    game = board(alice: ["Raid Captain", "Grizzly Bears"], step: :beginning_of_combat)
    pass_both(game)
    expect(pt(game, "Raid Captain")).to eq([2, 2])
    game.submit(type: "attack", object: obj_id(game, "Raid Captain"), target: "player:bob")
    expect(pt(game, "Raid Captain")).to eq([3, 3])
    expect(monitor_findings(game)).to be_empty
  end
end
