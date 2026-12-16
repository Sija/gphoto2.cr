require "./base"

module GPhoto2
  class CameraWidget
    # :nodoc:
    #
    # Shared by the widgets without a value (see `Base#has_value?`), i.e.
    # grouping the other widgets, or performing an action.
    module Valueless
      def has_value? : Bool
        false
      end

      protected def get_value
        raise ValuelessSettingError.new(name)
      end

      protected def set_value(value)
        raise ValuelessSettingError.new(name)
      end
    end
  end
end
