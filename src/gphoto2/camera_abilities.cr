require "./managed_struct"

module GPhoto2
  # Represents the abilities of a camera.
  class CameraAbilities
    include GPhoto2::ManagedStruct(LibGPhoto2::CameraAbilities)

    delegate :status, :device_type, :operations, :file_operations, :folder_operations,
      to: wrapped

    # Returns the abilities of the given *model* camera.
    #
    # Raises `GPhoto2::Error` if the model isn't supported, or `InvalidValueError`
    # if *model* contains a null byte (see `CameraAbilitiesList#lookup_model`).
    def self.find(model : String) : self
      context = Context.new
      list = CameraAbilitiesList.new(context)
      list[model]
    ensure
      list.try &.close
      context.try &.close
    end
  end
end
