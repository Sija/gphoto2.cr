require "../managed_struct"

module GPhoto2
  # Represents file information.
  class CameraFileInfo
    # Set of the fields with information available (see `Base#fields`).
    alias Fields = LibGPhoto2::CameraFileInfoFields

    # Status of the file (i.e. whether it has been downloaded).
    alias Status = LibGPhoto2::CameraFileStatus

    # Represents the information shared by the file, its preview
    # and its audio data.
    abstract class Base
      # include GPhoto2::ManagedStruct(LibGPhoto2::CameraFileInfo)

      # Returns the set of fields with information available.
      def fields : Fields
        wrapped.fields
      end

      # Returns `true` if the given *field* is set, `false` otherwise.
      def field?(field : Fields)
        fields.includes?(field)
      end

      # Returns whether the file has been downloaded, or `nil` if not set.
      def status : Status?
        wrapped.status if field?(:status)
      end

      # Returns the size of the file in bytes.
      def size : UInt64?
        wrapped.size.to_u64 if field?(:size)
      end

      # Returns the mime type of the file, lowercased and stripped of the
      # parameters (i.e. `; charset=utf-8`), or `nil` if it's unknown
      # (see `CameraFile::UNKNOWN_MIME_TYPES`) or malformed.
      def type : String?
        CameraFile.normalize_mime_type(GPhoto2.string_from(wrapped.type)) if field?(:type)
      end
    end
  end
end
