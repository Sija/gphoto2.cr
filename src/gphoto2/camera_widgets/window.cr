require "./base"
require "./valueless"

module GPhoto2
  class CameraWidget
    # Represents the root widget of the configuration (see
    # `Camera#window`), grouping the sections (see `#children`), rather
    # than having a value.
    class Window < Base
      include Valueless
    end
  end
end
