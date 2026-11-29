require "./base"
require "./dimensions"

module GPhoto2
  class CameraFileInfo
    # Represents file information.
    class File < Base
      include GPhoto2::ManagedStruct(LibGPhoto2::CameraFileInfoFile)
      include Dimensions

      # Returns `true` if the file is readable, `false` otherwise,
      # or `nil` if the permissions are not reported.
      def readable? : Bool?
        wrapped.permissions.read? if field?(:permissions)
      end

      # Returns `true` if the file is removable, `false` otherwise,
      # or `nil` if the permissions are not reported.
      def removable? : Bool?
        wrapped.permissions.delete? if field?(:permissions)
      end

      # Returns modification time, or `nil` if it's not set
      # (or out of the range supported by `Time`).
      def mtime : Time?
        GPhoto2.time_from(wrapped.mtime) if field?(:mtime)
      end
    end
  end
end
