# frozen_string_literal: true

module Enjine
  module Mechanics
    module Costs
      # "Remove N counters from among [permanents] you control" (CR 122.8 / 118.3): each choice is one
      # counter on one permanent; they are removed as the ability becomes cast.
      class RemoveCounters < Choosing
        primitive :cost, :remove_counters,
                  description: "Remove `count` counters (of kind `counter`, or any kind) from among permanents you " \
                               "control matching `filter` (default creature), one counter per choice. Removed as " \
                               "it becomes cast. `self: true`: only from this permanent (\"Remove two counters from " \
                               "Ghost-Spider\"). With `self: true` and a `counter` kind it needs no choice, so a mana " \
                               "ability may have it (\"Remove a charge counter from this: Add one mana of any color\").",
                  rules: %w[602.2b 601.2h 118.3 122.1 605.3a],
                  params: { "count" => "integer", "filter" => "filter (default creature)", "counter" => "counter name (optional)",
                            "self" => "true: from this permanent only" },
                  example: { "remove_counters" => { "count" => 3 } }

        def self.keys = %w[filter count counter self]
        def self.default_filter = "creature"

        def initialize(filter, count, other, params, errors, path)
          @counter = Mechanics.fetch_param(params, :counter)
          errors << "#{path}.counter: #{Counters.error(@counter)}" if @counter && Counters.error(@counter)
          @self = Mechanics.flag_param(params, :self, errors, path)
          super
        end

        # Counters still available: [object, kind] once per counter, minus those already chosen.
        def units(engine, object, chosen)
          taken = chosen.map { [it["object"], it["counter"]] }
          (@self ? [object.id] : matching(engine, object)).flat_map do |id|
            engine.object(id).counters.flat_map do |kind, n|
              next [] unless @counter.nil? || kind == @counter

              left = n - taken.count([id, kind])
              left.positive? ? [[id, kind]] * left : []
            end
          end
        end

        def payable?(engine, object) = units(engine, object, []).size >= count
        def choice_options(engine, object, chosen) = units(engine, object, chosen).uniq.map { { object: it[0], counter: it[1] } }
        def choose!(_engine, option) = { "object" => option[:object], "counter" => option[:counter] }

        def pay_chosen!(engine, _object, entries)
          entries.each { engine.remove_counters!(engine.object(it["object"]), it["counter"], 1) }
        end

        # "Remove a charge counter from this" names both the permanent and the kind, so paying it needs no choice: a
        # mana ability may have it (CR 605.3a), and pays it at once with #pay_at_once!.
        def at_once? = @self && !@counter.nil?

        def pay_at_once!(engine, object) = engine.remove_counters!(object, @counter, count)

        # How many times it could be paid now (a mana ability without {T} may be activated again, CR 605.3a).
        def times_payable(object) = object.counters.fetch(@counter, 0) / count

        def to_s = "Remove #{count} #{"#{@counter} " if @counter}counters from #{@self ? "this" : "among #{what}s you control"}"
      end
    end
  end
end
