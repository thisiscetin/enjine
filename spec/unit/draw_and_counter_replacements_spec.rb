# frozen_string_literal: true

# Data validation and descriptions of draw_replacement's `plus` and `if` (CR 614.11, 121.2, 604.2) and the
# `exile_instead` option of counter and counter_unless_pays (CR 701.6a, 614.1a).
RSpec.describe "Draw replacements and exiling countered spells (unit)" do
  def errors_of(category, data) = [].tap { Enjine::Mechanics.build_entry(category, data, it, "x", targets_count: 1) }
  def built(category, data) = Enjine::Mechanics.build_entry(category, data, [], "x", targets_count: 1)

  it "draw_replacement takes exactly one of amount and plus, and a valid condition" do
    expect(errors_of(:ability, { "draw_replacement" => { "plus" => 1, "if" => { "hand_size" => "you", "at_most" => 1 } } }))
      .to eq([])
    expect(errors_of(:ability, { "draw_replacement" => {} })).to eq(["x.draw_replacement: needs exactly one of amount, plus"])
    expect(errors_of(:ability, { "draw_replacement" => { "amount" => 2, "plus" => 1 } }))
      .to eq(["x.draw_replacement: needs exactly one of amount, plus"])
    expect(errors_of(:ability, { "draw_replacement" => { "amount" => 1 } })).to eq(["x.draw_replacement.amount: must be an integer >= 2"])
    expect(errors_of(:ability, { "draw_replacement" => { "plus" => "lots" } }).first).to start_with("x.draw_replacement.plus")
    expect(errors_of(:ability, { "draw_replacement" => { "plus" => 1, "if" => { "moon" => true } } }).first)
      .to start_with("x.draw_replacement.if: unknown condition")
    expect(errors_of(:ability, { "draw_replacement" => { "plus" => 1, "unless" => {} } }).first).to include("unless")
  end

  it "describes both modes and the condition" do
    expect(built(:ability, { "draw_replacement" => { "amount" => 2 } }).to_s).to eq("if you would draw a card, draw 2 instead")
    expect(built(:ability, { "draw_replacement" => { "plus" => 1, "if" => { "hand_size" => "you", "at_most" => 1 } } }).to_s)
      .to start_with("as long as ").and end_with("if you would draw one or more cards, draw that many plus 1 instead")
  end

  it "exile_instead must be true or false on counter and counter_unless_pays" do
    expect(errors_of(:effect, { "counter" => { "to" => { "target" => 0 }, "exile_instead" => true } })).to eq([])
    expect(errors_of(:effect, { "counter" => { "to" => { "target" => 0 }, "exile_instead" => "yes" } }))
      .to eq(["x.counter.exile_instead: must be true or false"])
    expect(errors_of(:effect, { "counter_unless_pays" => { "mana" => "{3}", "to" => { "target" => 0 }, "exile_instead" => 1 } }))
      .to eq(["x.counter_unless_pays.exile_instead: must be true or false"])
    expect(built(:effect, { "counter_unless_pays" => { "mana" => "{3}", "to" => { "target" => 0 }, "exile_instead" => true } }).to_s)
      .to end_with("; if countered this way, exile it instead")
  end
end
