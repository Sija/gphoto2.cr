require "./base"

module GPhoto2
  class CameraWidget
    # Represents a section, grouping the other widgets (see `#children`),
    # rather than having a value.
    class Section < Base
      def has_value? : Bool
        false
      end

      protected def get_value
        raise NotImplementedError.new
      end

      protected def set_value(value)
        raise NotImplementedError.new
      end
    end
  end
end
