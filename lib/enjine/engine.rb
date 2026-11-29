# frozen_string_literal: true

module Enjine
  # The rules state machine.
  #
  # No Ruby call stack ever holds game progress: everything lives in State, so a
  # game can be exported at any decision and resumed elsewhere. #advance! runs the
  # game forward until a player must decide something (state.pending) or the game ends.
  class Engine
    HAND_SIZE = 7
    MAX_MULLIGANS = 7

    attr_accessor :state
    attr_reader :catalog

    def initialize(catalog, state, &emit)
      @catalog = catalog
      @state = state
      @emit = emit
    end

    def emit(event)
      touch! if volatile_layers? || Characteristics::LAYER_EVENTS.include?(event.class)
      record_history!(event) # before triggers look at it (see Engine::TurnHistory)
      # Recording reads characteristics (the types a permanent entered or attacked with), so a layer pass may have
      # run on the history as it was before this event. A static whose condition or bonus reads this turn's history
      # ("as long as a land entered under your control this turn") must see the new entry (CR 604.2, 611.3a, 613.4c).
      touch! if volatile_layers?
      @emit.call(event)
      watch_triggers!(event)
      check_crime!(event) # CR 700.13 (Engine::Crimes)
    end

    def name(index) = state.players[index].name
    def names = state.players.map(&:name)
    def player(index) = state.players[index]
    def active_player = state.players[state.active]
    def definition(object) = catalog.fetch(object.card)
    # A spell that left the stack while resolving stands in for itself until it has resolved (Engine::Resolution).
    def object(id) = state.objects.fetch(id) { resolving_stand_in(id) || raise(KeyError, "key not found: #{id.inspect}") }
    # The object, or that stand-in; nil for an object that no longer exists.
    def find_object(id) = state.objects[id] || resolving_stand_in(id)
    def ask!(pending) = state.pending = pending
    def step = Steps.fetch(state.step)
    def attackers = state.attackers

    # ---- decisions --------------------------------------------------------------

    def options
      return [] unless state.pending

      @options_memo = {}
      Decisions.fetch(state.pending["kind"]).options(self, state.pending)
    ensure
      @options_memo = nil
    end

    def submit!(option)
      Decisions.fetch(state.pending["kind"]).submit(self, state.pending, option)
      advance!
    end
  end
end
