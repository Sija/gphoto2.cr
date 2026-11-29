require "uuid"

module GPhoto2
  class Camera
    # Provides the identification of the camera (see `#id`).
    module ID
      # Namespace of the camera IDs (see `#id`).
      UUID_NS = UUID.new("cc4daadf-37f5-4a30-8f1b-33a49a08e012")

      # Returns the serial number of the camera if present.
      def serialnumber : String?
        # Taken from the configuration, if read already
        if @window
          return config["serialnumber"]?.try(&.value?).try(&.to_s)
        end

        # Camera drivers might not support configuration at all
        single_config?("serialnumber", &.value?.try(&.to_s))
      end

      # Returns the ID of the camera.
      #
      # WARNING: this ID is not guaranteed to be unique.
      getter id : UUID do
        id = "#{model}-#{serialnumber || port}"
        UUID.v5(id, UUID_NS)
      end
    end
  end
end
