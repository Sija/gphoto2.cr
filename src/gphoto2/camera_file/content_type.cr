require "mime"

module GPhoto2
  class CameraFile
    # Mime types too generic to be relied upon, which are given up in favor
    # of a more specific one (if any) from the other sources (see `#content_type`).
    WEAK_MIME_TYPES = {
      LibGPhoto2::GP_MIME_RAW,
    }

    # Mime types of the file extensions used by the cameras, missing from
    # the `MIME` database (which depends on the system it's running on).
    private EXTENSION_MIME_TYPES = {
      "arw"  => LibGPhoto2::GP_MIME_ARW,
      "cr2"  => LibGPhoto2::GP_MIME_CR2,
      "cr3"  => LibGPhoto2::GP_MIME_CR3,
      "crw"  => LibGPhoto2::GP_MIME_CRW,
      "dng"  => LibGPhoto2::GP_MIME_DNG,
      "heic" => "image/heic",
      "heif" => "image/heif",
      "hif"  => "image/heif",
      "jpg"  => LibGPhoto2::GP_MIME_JPEG,
      "jpeg" => LibGPhoto2::GP_MIME_JPEG,
      "m2ts" => LibGPhoto2::GP_MIME_AVCHD,
      "mts"  => LibGPhoto2::GP_MIME_AVCHD,
      "nef"  => LibGPhoto2::GP_MIME_NEF,
      "orf"  => "image/x-olympus-orf",
      "pef"  => "image/x-pentax-pef",
      "raf"  => LibGPhoto2::GP_MIME_RAF,
      "rw2"  => LibGPhoto2::GP_MIME_RW2,
      "srw"  => "image/x-samsung-srw",
      "thm"  => LibGPhoto2::GP_MIME_JPEG,
    }

    # Valid mime type (`type/subtype`), see RFC 6838, section 4.2.
    private MIME_TYPE_REGEX = /\A[a-z0-9][a-z0-9!#$&^_.+-]*\/[a-z0-9][a-z0-9!#$&^_.+-]*\z/

    # Returns the media type of the file, or `nil` if it can't be told.
    #
    # Consults, in order (and only as far as needed):
    #
    # - the mime type of the file data, once it's at hand (i.e. downloaded,
    #   or a preview), as set by the camera driver
    # - the mime type reported by the camera in the file `#info`, for files
    #   stored on the camera, without downloading them
    # - the file name extension, i.e. `image/x-canon-cr2` for `IMG_0001.CR2`
    #
    # The first one known wins, unless it's too generic (see `WEAK_MIME_TYPES`)
    # while any of the next ones is more specific. The mime types are lowercased
    # and stripped of the parameters (i.e. `; charset=utf-8`), and the unknown
    # (see `UNKNOWN_MIME_TYPES`) or malformed ones are skipped.
    #
    # ```
    # file = camera.blob("/store_00010001/DCIM/100CANON/IMG_0001.CR2")
    # file.content_type # => "image/x-canon-cr2"
    # ```
    #
    # NOTE: Failing to get the file `#info` is not an error here (the next
    # source is consulted then), unless the operation has been cancelled
    # (see `Context#cancel_callback`). Once got, it's cached, since it
    # might take the camera I/O.
    def content_type : String?
      weak_type = nil
      each_content_type do |type|
        return type unless type.in?(WEAK_MIME_TYPES)
        weak_type ||= type
      end
      weak_type
    end

    # :nodoc:
    #
    # Returns the mime type for the given file *path*, based on its extension,
    # or `nil` if it can't be told.
    protected def self.content_type_from_extension(path : Path) : String?
      extension = path.extension.downcase
      return if extension.size < 2

      EXTENSION_MIME_TYPES[extension.lchop]? ||
        MIME.from_extension?(extension).try { |type| normalize_mime_type(type) }
    end

    # :nodoc:
    #
    # Returns the given mime *type* lowercased and stripped of the parameters,
    # or `nil` if it's empty, unknown (see `UNKNOWN_MIME_TYPES`) or malformed.
    protected def self.normalize_mime_type(type : String) : String?
      type = type.partition(';').first.strip.downcase
      type if type.matches?(MIME_TYPE_REGEX) && !type.in?(UNKNOWN_MIME_TYPES)
    end

    # Mime type reported in the file `#info`, wrapped in a tuple once known,
    # since it might be `nil`.
    @info_content_type : {String?}?

    private def each_content_type(&)
      # Before downloading, it's the one set by `gp_file_new` anyway
      if @data_and_size || (preview? && ptr?)
        mime_type.try { |type| yield type }
      end
      unless preview?
        info_content_type.try { |type| yield type }
      end
      CameraFile.content_type_from_extension(path).try { |type| yield type }
    end

    private def info_content_type : String?
      if cached = @info_content_type
        return cached.first
      end
      rc = LibGPhoto2.gp_camera_file_get_info(@camera, folder, name, out info, context)

      # Cancellation (see `Context#cancel_callback`) must not be mistaken
      # for the file info not being available, while the other errors
      # might be transient, and so aren't cached
      return unless context.check?(rc, &.!= LibGPhoto2::GP_ERROR_CANCEL)

      type = CameraFileInfo.new(info).file?.try(&.type)
      @info_content_type = {type}
      type
    end
  end
end
