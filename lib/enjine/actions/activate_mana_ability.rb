# frozen_string_literal: true

module Enjine
  module Actions
    # CR 605.3a: a player may activate a mana ability whenever they have priority.
    # It resolves immediately (CR 605.3b). Mana is always tapped manually, one source at a time.
    class ActivateManaAbility
      def self.doc
        '`{type: "activate_mana", object: id, ability: ref}` — activate a mana ability; it resolves immediately ' \
          '(CR 605.3). `mana: "{G}{G}"` names the mana when it is chosen as the ability is activated; `tap: id` names ' \
          'the permanent tapped for a "tap an untapped creature you control" cost (CR 602.2b).'
      end

      def self.options(engine, index)
        engine.mana_activation_options(engine.all_mana_sources(index))
      end

      def self.perform(engine, index, option)
        engine.activate_mana_ability!(index, option[:object], option[:ability], option[:mana], option[:tap])
        engine.action_taken!(index)
      end
    end
    register("activate_mana", ActivateManaAbility)
  end
end
