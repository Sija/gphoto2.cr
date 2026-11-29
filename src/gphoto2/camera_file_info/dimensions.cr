module GPhoto2
  class CameraFileInfo
    # Provides the dimensions of the image (i.e. `File` or `Preview`).
    module Dimensions
      # Returns the width in pixels, or `nil` if it's not set
      # (or out of the `Int32` range, since cameras might report bogus values).
      def width : Int32?
        dimension(:width, wrapped.width)
      end

      # Returns the height in pixels, or `nil` if it's not set
      # (or out of the `Int32` range, since cameras might report bogus values).
      def height : Int32?
        dimension(:height, wrapped.height)
      end

      private def dimension(field : Fields, value : UInt32) : Int32?
        value.to_i32 if field?(field) && value <= Int32::MAX
      end
    end
  end
end
