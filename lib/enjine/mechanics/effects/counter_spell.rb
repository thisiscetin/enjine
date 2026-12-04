# frozen_string_literal: true

module Enjine
  module Mechanics
    module Effects
      # Counter a spell or ability (CR 701.6).
      class CounterSpell < Effect
        primitive :effect, :counter, description: "Counter each referenced spell or ability: a spell leaves the " \
                                                  "stack for its owner's graveyard (for exile with `exile_instead: " \
                                                  "true`) without resolving, an ability ceases to exist. A spell " \
                                                  "that can't be countered stays.",
                                     rules: %w[701.6a 701.6b 101.2 614.1a],
                                     params: { "to" => "selector", "exile_instead" => "boolean: \"if that spell is " \
                                                                                      "countered this way, exile it instead\"" },
                                     example: { "counter" => { "to" => { "target" => 0 } } }
        def self.keys = %w[to exile_instead if]

        attr_reader :exile_instead

        def setup(params, errors, path) = @exile_instead = Mechanics.flag_param(params, :exile_instead, errors, path)

        def apply(engine, ctx)
          refs(engine, ctx).each { engine.counter!(it, exile: exile_instead) if engine.state.stack.include?(it) }
        end
      end
    end
  end
end
