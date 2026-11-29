require "./radio"

module GPhoto2
  class CameraWidget
    # Represents a choice of one of the predefined values (see `#choices`),
    # same as `Radio`, but meant to be displayed as a drop-down menu.
    class Menu < Radio
    end
  end
end
