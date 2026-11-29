# frozen_string_literal: true

module Enjine
  # A frozen, compiled pairing of two ready players. Compile once, spawn many games:
  #
  #   setup = Enjine::Setup.new(alice, bob)
  #   game  = setup.new_game(seed: 42)
  #
  # The catalog and decklists are captured at compile time and shared by every game,
  # so later deck edits never affect an existing Setup.
  #
  # `permanent_limit:` (off by default; not a rule of the game) ends a game as a draw, with the reason
  # "permanent_limit", once more than that many permanents are on the battlefield: for simulations, where a
  # board that keeps doubling would make every decision slower than the last.
  #
  # `format:` picks the rules (Enjine::Format): constructed by default; `:duel_commander` plays Commander
  # (CR 903), and each deck then names its commander.
  class Setup
    attr_reader :players, :catalog, :decklists, :outside, :format, :commanders, :permanent_limit

    def initialize(*players, format: Format::CONSTRUCTED, permanent_limit: nil)
      @format = Format.fetch(format)
      unless permanent_limit.nil? || (permanent_limit.is_a?(Integer) && permanent_limit.positive?)
        raise ArgumentError, "permanent_limit must be a positive Integer or nil, got #{permanent_limit.inspect}"
      end

      @permanent_limit = permanent_limit
      players = players.flatten
      raise ArgumentError, "a game needs exactly 2 players" unless players.size == 2
      raise ArgumentError, "player names must differ" if players.map(&:name).uniq.size != 2

      players.each { |p| raise PlayerNotReady.new(p.deck.errors(@format), name: p.name) unless p.ready?(@format) }

      @players = players.freeze
      @catalog = Catalog.new
      players.each { |p| @catalog.merge(p.deck.catalog) }
      @catalog.freeze
      @decklists = players.map { |p| p.deck.card_ids.freeze }.freeze
      @outside = players.map { |p| p.deck.outside_ids.freeze }.freeze # CR 400.11a: the cards they own outside the game
      @commanders = players.map { |p| p.deck.commander }.freeze # CR 903.3: the card each player leads with, or nil
      freeze
    end

    def names = @players.map(&:name)

    def new_game(seed:)
      Game.start(catalog: @catalog, names: names, decklists: @decklists, seed: seed, outside: @outside,
                 format: @format, commanders: @commanders, permanent_limit: @permanent_limit).tap do |game|
        @players.each { |p| p.seat(game) }
      end
    end

    # Resumes a game from a snapshot produced by Game#export.
    def import(snapshot)
      Game.import(snapshot, catalog: @catalog).tap do |game|
        @players.each { |p| p.seat(game) if game.names.include?(p.name) }
      end
    end
  end
end
