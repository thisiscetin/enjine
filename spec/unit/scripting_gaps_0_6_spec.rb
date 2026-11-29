# frozen_string_literal: true

# Data and validation of the 0.6 scripting gaps: colorless hybrid symbols (CR 107.4e), copy exceptions that set
# types (CR 707.9b, 205.1a), color_count filters (CR 105.2a-c), counters in mana abilities (CR 605.3a) and the cost
# payment order (CR 601.2h).
RSpec.describe "Scripting gap primitives of 0.6 (CR 107.4e, 707.9b, 205.1a, 105.2, 605.3a, 601.2h)" do
  def build(kind, data, errors = [])
    [Enjine::Mechanics.build_entry(kind, data, errors, "x"), errors]
  end

  describe "colorless hybrid symbols (CR 107.4, 107.4e, 202.2d, 202.3f)" do
    it "parses {C/W} as a hybrid symbol payable by colorless or white mana" do
      cost = Enjine::Mana::Cost.parse("{2}{C/W}{C/G}")
      expect([cost.hybrid, cost.mana_value, cost.colors, cost.symbols_of(:W)]).to eq([[%i[C W], %i[C G]], 4, %i[W G], 1])
      expect(cost.requirements).to eq([%i[C W], %i[C G]])
      expect(cost.to_s).to eq("{2}{C/W}{C/G}")
    end

    it "rejects a colorless half second, and two colorless halves" do
      %w[{W/C} {C/C}].each do |text|
        errors = []
        Enjine::Mana.parse_cost(text, errors)
        expect(errors).not_to be_empty
      end
    end
  end

  describe "copy exceptions with replace (CR 707.9b, 205.1a, 205.1b)" do
    def except(raw, errors = []) = [Enjine::Mechanics::CopyExcept.build(raw, errors, "except"), errors]

    def chars(types:, subtypes:)
      Enjine::Characteristics.new(name: "x", mana_cost: nil, colors: [], types: types, supertypes: [], subtypes: subtypes,
                                  keywords: [], abilities: [], power: 1, toughness: 1, loyalty: nil)
    end

    it "builds `replace` from lists it also gives, and shows it" do
      built, errors = except({ "subtypes" => ["dragon"], "supertypes" => ["legendary"], "replace" => %w[subtypes supertypes] })
      expect(errors).to be_empty
      expect(built["replace"]).to eq(%w[subtypes supertypes])
      expect(Enjine::Mechanics::CopyExcept.to_s(built)).to include("only subtypes dragon", "only supertypes legendary")
    end

    it "rejects replace lists that are empty, repeated, unknown or not given" do
      [[], %w[subtypes subtypes], ["colors"], ["types"], "subtypes"].each do |bad|
        _, errors = except({ "subtypes" => ["dragon"], "replace" => bad })
        expect(errors.join).to include("except.replace")
      end
    end

    it "sets the creature types and keeps other subtypes unless the card types are set too" do
      vehicle = chars(types: %i[artifact creature], subtypes: %i[vehicle golem])
      only_subtypes = { "subtypes" => ["dinosaur"], "replace" => ["subtypes"] }
      both = { "types" => ["creature"], "subtypes" => ["dinosaur"], "replace" => %w[types subtypes] }
      expect(Enjine::Engine::Copies.apply_exceptions(vehicle, only_subtypes).subtypes).to eq(%i[vehicle dinosaur])
      expect(Enjine::Engine::Copies.apply_exceptions(vehicle, both).then { [it.types, it.subtypes] }).to eq([[:creature], [:dinosaur]])
      expect(Enjine::Engine::Copies.apply_exceptions(vehicle, { "supertypes" => ["legendary"], "replace" => ["supertypes"] })
        .supertypes).to eq([:legendary])
    end
  end

  describe "color_count filters (CR 105.2a-c)" do
    it "accepts integer bounds from 0 to 5 and describes them" do
      filter, errors = build(:filter, { "creature" => { "color_count" => { "at_least" => 2, "at_most" => 3 } } })
      expect(errors).to be_empty
      expect(filter.to_s).to include("with number of colors 2 or greater and 3 or less")
    end

    it "rejects other bounds" do
      [{}, { "equal" => 6 }, { "equal" => "x" }, { "most" => 1 }, 1].each do |bad|
        _, errors = build(:filter, { "permanent" => { "color_count" => bad } })
        expect(errors.join).to include("color_count")
      end
    end
  end

  describe "counters in mana abilities (CR 605.1a, 605.3a)" do
    def charge(count = 1) = { "remove_counters" => { "count" => count, "counter" => "charge", "self" => true } }

    it "allows removing a named counter from the source, and nothing else that needs a choice" do
      _, errors = build(:ability, { "mana" => { "cost" => [charge],
                                                "produce" => "{C}" } })
      expect(errors).to be_empty
      [{ "count" => 1, "self" => true }, { "count" => 1, "counter" => "charge" }].each do |params|
        _, errors = build(:ability, { "mana" => { "cost" => [{ "remove_counters" => params }], "produce" => "{C}" } })
        expect(errors.join).to include("can't need a choice")
      end
    end

    it "repeats only when every cost removes counters from the source" do
      ability, = build(:ability, { "mana" => { "cost" => [charge(2)],
                                               "produce" => "{C}" } })
      tapping, = build(:ability, { "mana" => { "cost" => ["tap", charge],
                                               "produce" => "{C}" } })
      obj = Struct.new(:counters).new({ "charge" => 5 })
      expect([ability.repeats(obj), tapping.repeats(obj)]).to eq([2, 1])
    end

    it "validates add_counters" do
      ok, errors = build(:ability, { "mana" => { "cost" => ["tap"], "produce" => "{C}", "add_counters" => { "counter" => "point" } } })
      expect([errors, ok.add_counters, ok.to_s]).to eq([[], ["point", 1], "{T}: Add {C}. Put 1 point counter(s) on this."])
      [{ "counter" => "point", "amount" => -1 }, { "counter" => 3 }, { "counter" => "point", "extra" => 1 }, "point"].each do |bad|
        _, errors = build(:ability, { "mana" => { "cost" => ["tap"], "produce" => "{C}", "add_counters" => bad } })
        expect(errors.join).to include("add_counters")
      end
    end
  end

  describe "cost payment order (CR 601.2h)" do
    it "puts the costs that take the source away last, keeping the others in order" do
      costs = %w[sacrifice tap exile_self].map { build(:cost, it).first } + [build(:cost, { "pay_life" => 1 }).first]
      order = Enjine::Mechanics::Costs.payment_order(costs).map(&:last)
      expect(order).to eq([1, 3, 0, 2])
    end
  end
end
