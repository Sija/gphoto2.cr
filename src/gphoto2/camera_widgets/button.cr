require "./base"

module GPhoto2
  class CameraWidget
    # Represents a button, performing an action on the camera
    # (i.e. autofocusing) when triggered, rather than having a value.
    class Button < Base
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
