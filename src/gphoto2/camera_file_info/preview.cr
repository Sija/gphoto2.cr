require "./base"
require "./dimensions"

module GPhoto2
  class CameraFileInfo
    # Represents preview information.
    class Preview < Base
      include GPhoto2::ManagedStruct(LibGPhoto2::CameraFileInfoPreview)
      include Dimensions
    end
  end
end
