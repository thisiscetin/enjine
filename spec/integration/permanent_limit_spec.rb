# frozen_string_literal: true

RSpec.describe "The permanent limit (an opt-in guard for simulations, not a rule of the game)" do
  def setup_with(limit)
    players = %w[alice bob].map { Enjine::Player.new(name: it, deck: basics_deck) }
    Enjine::Setup.new(*players, permanent_limit: limit)
  end

  # Both players play a land whenever they can and otherwise pass, until the game ends or `turns` have passed.
  def play_lands(game, turns: 6)
    200.times do
      break if game.over? || game.turn > turns

      options = game.legal_options
      choice = options.find { it[:type] == "play_land" } || options.find { %w[pass discard].include?(it[:type]) }
      game.submit(choice || options.first)
    end
    game
  end

  it "draws the game once more permanents than the limit are on the battlefield" do
    game = play_lands(through_pregame(setup_with(2).new_game(seed: 3)))
    expect(game.result).to eq("winner" => nil, "reason" => "permanent_limit")
    expect(game.state.battlefield.size).to eq(3)
    expect(game.pending_decision).to be_nil
    expect(game.history.last.events.map(&:type)).to include("game_ended")
  end

  it "is off unless set, and leaves such a snapshot unchanged" do
    game = play_lands(through_pregame(setup_with(nil).new_game(seed: 3)))
    expect(game).not_to be_over
    expect(game.state.battlefield.size).to be > 3
    expect(game.to_h["state"]).not_to have_key("permanent_limit")
  end

  it "keeps a game with exactly the limit going" do
    game = play_lands(through_pregame(setup_with(2).new_game(seed: 3)), turns: 2)
    expect(game.state.battlefield.size).to eq(2)
    expect(game).not_to be_over
  end

  it "is carried by snapshots, forks and restarts, and replays the same way" do
    setup = setup_with(2)
    game = through_pregame(setup.new_game(seed: 3))
    copies = [setup.import(game.export), game.fork]
    copies.each { expect(play_lands(it).result["reason"]).to eq("permanent_limit") }
    finished = play_lands(game)
    expect(setup.new_game(seed: 3).apply(finished.decision_log).result).to eq(finished.result)
    expect(finished.restart.state.permanent_limit).to eq(2)
  end

  it "leaves the winner of a game a player lost at the same time" do
    game = build_game do
      turn 2, active: "bob", step: :upkeep
      player("alice") { battlefield "Forest", count: 3 }
      player("bob", life: 0)
    end
    game.state.permanent_limit = 1
    game.submit(type: "pass")
    expect(game.result).to eq("winner" => "alice", "reason" => "life")
  end

  it "rejects a limit that isn't a positive Integer, in a setup or a snapshot" do
    [0, -1, 1.5, "10"].each do |bad|
      expect { setup_with(bad) }.to raise_error(ArgumentError, /permanent_limit/)
    end
    setup = setup_with(5)
    data = setup.new_game(seed: 1).to_h
    data["state"]["permanent_limit"] = 0
    expect { setup.import(data) }.to raise_error(Enjine::InvalidSnapshot, /permanent_limit/)
  end
end
