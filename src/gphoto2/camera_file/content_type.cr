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
      "3fr"  => "image/x-hasselblad-3fr",
      "3gp"  => "video/3gpp",
      "arw"  => LibGPhoto2::GP_MIME_ARW,
      "avi"  => LibGPhoto2::GP_MIME_AVI,
      "bmp"  => LibGPhoto2::GP_MIME_BMP,
      "cr2"  => LibGPhoto2::GP_MIME_CR2,
      "cr3"  => LibGPhoto2::GP_MIME_CR3,
      "crw"  => LibGPhoto2::GP_MIME_CRW,
      "dng"  => LibGPhoto2::GP_MIME_DNG,
      "gif"  => "image/gif",
      "heic" => "image/heic",
      "heif" => "image/heif",
      "hif"  => "image/heif",
      "iiq"  => "image/x-phaseone-iiq",
      "jpg"  => LibGPhoto2::GP_MIME_JPEG,
      "jpeg" => LibGPhoto2::GP_MIME_JPEG,
      "lrv"  => "video/mp4",
      "m2ts" => LibGPhoto2::GP_MIME_AVCHD,
      "m4a"  => "audio/mp4",
      "mov"  => LibGPhoto2::GP_MIME_QUICKTIME,
      "mp3"  => LibGPhoto2::GP_MIME_MP3,
      "mp4"  => "video/mp4",
      "mpeg" => LibGPhoto2::GP_MIME_MPEG,
      "mpg"  => LibGPhoto2::GP_MIME_MPEG,
      # Still images, despite the `video/` of libgphoto2, kept for consistency
      # with the mime type reported by its camera drivers
      "mpo"  => LibGPhoto2::GP_MIME_MPO,
      "mts"  => LibGPhoto2::GP_MIME_AVCHD,
      "nef"  => LibGPhoto2::GP_MIME_NEF,
      "nrw"  => "image/x-nikon-nrw",
      "orf"  => "image/x-olympus-orf",
      "pef"  => "image/x-pentax-pef",
      "pgm"  => LibGPhoto2::GP_MIME_PGM,
      "png"  => LibGPhoto2::GP_MIME_PNG,
      "pnm"  => LibGPhoto2::GP_MIME_PNM,
      "ppm"  => LibGPhoto2::GP_MIME_PPM,
      "raf"  => LibGPhoto2::GP_MIME_RAF,
      "rw2"  => LibGPhoto2::GP_MIME_RW2,
      "rwl"  => "image/x-leica-rwl",
      "sr2"  => "image/x-sony-sr2",
      "srf"  => "image/x-sony-srf",
      "srw"  => "image/x-samsung-srw",
      "thm"  => LibGPhoto2::GP_MIME_JPEG,
      "tif"  => LibGPhoto2::GP_MIME_TIFF,
      "tiff" => LibGPhoto2::GP_MIME_TIFF,
      "wav"  => LibGPhoto2::GP_MIME_WAV,
      "webp" => "image/webp",
      "x3f"  => "image/x-sigma-x3f",
    }

    # Leading bytes (aka magic numbers) of the image formats used for the
    # previews (see `Camera#preview`), along with their mime types.
    private MAGIC_MIME_TYPES = {
      {Bytes[0xFF, 0xD8, 0xFF], LibGPhoto2::GP_MIME_JPEG},
      {Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], LibGPhoto2::GP_MIME_PNG},
      {"GIF87a".to_slice, "image/gif"},
      {"GIF89a".to_slice, "image/gif"},
      {"II*\0".to_slice, LibGPhoto2::GP_MIME_TIFF},
      {"MM\0*".to_slice, LibGPhoto2::GP_MIME_TIFF},
      # Short enough to match the data of other formats now and then,
      # which is fine for the previews of unknown mime type only
      {"BM".to_slice, LibGPhoto2::GP_MIME_BMP},
    }

    # Mime types of the Netpbm formats, by the digit following the `P`
    # of their magic number (the plain and raw variants alike).
    private NETPBM_MIME_TYPES = {
      '1' => "image/x-portable-bitmap",
      '2' => LibGPhoto2::GP_MIME_PGM,
      '3' => LibGPhoto2::GP_MIME_PPM,
      '4' => "image/x-portable-bitmap",
      '5' => LibGPhoto2::GP_MIME_PGM,
      '6' => LibGPhoto2::GP_MIME_PPM,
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
    # - the file name extension, i.e. `image/x-canon-cr2` for `IMG_0001.CR2`,
    #   or for the previews of unknown mime type (named `PREVIEW_FILENAME`,
    #   which tells nothing), the leading bytes of their data instead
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
    # might take the camera I/O. So is the camera not supporting it, unlike
    # the other errors, which might be transient (i.e. the file not found
    # in the outdated listing of the folder, cached by libgphoto2).
    #
    # NOTE: The extensions missing from `EXTENSION_MIME_TYPES` are looked up
    # in the `MIME` database, which gets loaded upon its first use, in a way
    # that isn't thread-safe. With multi-threading enabled (`-Dpreview_mt`
    # or `-Dexecution_context`), make sure it's loaded upfront (i.e. by
    # calling `MIME.init`) before using it from multiple threads.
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

    # :nodoc:
    #
    # Returns the mime type of the image formats used for the previews
    # (see `MAGIC_MIME_TYPES`), told by the leading bytes of their *data*,
    # or `nil` if it can't be told.
    protected def self.content_type_from_data(data : Bytes) : String?
      MAGIC_MIME_TYPES.each do |magic, type|
        return type if data[0, magic.size]? == magic
      end
      # i.e. `P6\n640 480\n255\n...`
      if data.size > 2 && data[0] == 'P'.ord && data[2].unsafe_chr.ascii_whitespace?
        NETPBM_MIME_TYPES[data[1].unsafe_chr]?
      end
    end

    # Mime type reported in the file `#info`, wrapped in a tuple once known,
    # since it might be `nil`.
    @info_content_type : {String?}?

    private def each_content_type(&)
      # Before downloading, it's the one set by `gp_file_new` anyway
      if @data_and_size || (preview? && ptr?)
        mime_type.try { |type| yield type }
      end
      if !preview?
        info_content_type.try { |type| yield type }
      elsif @path.to_s == PREVIEW_FILENAME
        # Not named after the mime type of the data, since it's unknown
        # (see `#adopt_preview_name`), so the extension is but a placeholder
        data_content_type.try { |type| yield type }
        return
      end
      CameraFile.content_type_from_extension(path).try { |type| yield type }
    end

    # Data of closed previews is gone, and can't be downloaded again.
    private def data_content_type : String?
      return unless ptr?

      data, size = data_and_size
      return if data.null? || size.zero?

      # Enough for any of the magic numbers
      CameraFile.content_type_from_data(Bytes.new(data, Math.min(size, 16).to_i, read_only: true))
    end

    private def info_content_type : String?
      if cached = @info_content_type
        return cached.first
      end
      rc = LibGPhoto2.gp_camera_file_get_info(@camera, folder, name, out info, context)

      # Cancellation (see `Context#cancel_callback`) must not be mistaken
      # for the file info not being available, while the errors other than
      # it not being supported might be transient, and so aren't cached
      unless context.check?(rc, &.!= LibGPhoto2::GP_ERROR_CANCEL)
        @info_content_type = {nil} if rc == LibGPhoto2::GP_ERROR_NOT_SUPPORTED
        return
      end
      type = CameraFileInfo.new(info).file?.try(&.type)
      @info_content_type = {type}
      type
    end
  end
end
