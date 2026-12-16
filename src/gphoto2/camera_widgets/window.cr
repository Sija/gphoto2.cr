require "./base"

module GPhoto2
  class CameraWidget
    # Represents the root widget of the configuration (see
    # `Camera#window`), grouping the sections (see `#children`), rather
    # than having a value.
    class Window < Base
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
