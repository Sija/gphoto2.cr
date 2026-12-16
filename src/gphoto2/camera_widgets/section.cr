require "./base"
require "./valueless"

module GPhoto2
  class CameraWidget
    # Represents a section, grouping the other widgets (see `#children`),
    # rather than having a value.
    class Section < Base
      include Valueless
    end
  end
end
