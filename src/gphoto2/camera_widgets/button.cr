require "./base"
require "./valueless"

module GPhoto2
  class CameraWidget
    # Represents a button, performing an action on the camera
    # (i.e. autofocusing) when triggered, rather than having a value.
    class Button < Base
      include Valueless
    end
  end
end
