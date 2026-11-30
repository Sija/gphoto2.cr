module GPhoto2
  # :nodoc:
  #
  # Mime types, as used by libgphoto2 and its camera drivers.
  #
  # ```
  # GPhoto2::MimeType.normalize("Image/JPEG; q=1")   # => "image/jpeg"
  # GPhoto2::MimeType.from_filename?("IMG_0001.CR2") # => "image/x-canon-cr2"
  # ```
  module MimeType
    extend self

    # The mime type of the new files, as set by libgphoto2.
    DEFAULT = "unknown/unknown"

    # The mime types used by libgphoto2 (and its camera drivers)
    # for the data of unknown type.
    UNKNOWN = {
      DEFAULT,
      LibGPhoto2::GP_MIME_UNKNOWN,
      "application/x-unknown",
    }

    # Mime types too generic to be relied upon, which are given up in favor
    # of a more specific one (if any) from the other sources (see `CameraFile#content_type`).
    WEAK = {
      LibGPhoto2::GP_MIME_RAW,
    }

    # The longest mime type (in bytes) libgphoto2 holds, since it copies
    # them into a fixed-size buffer (with `strncpy`), leaving the longer
    # ones unterminated.
    MAX_BYTESIZE = 63

    # Mime types of the file formats used by the cameras, by their extension.
    private EXTENSIONS = {
      "3fr"  => "image/x-hasselblad-3fr",
      "3gp"  => "video/3gpp",
      "arq"  => "image/x-sony-arq",
      "arw"  => LibGPhoto2::GP_MIME_ARW,
      "avi"  => LibGPhoto2::GP_MIME_AVI,
      "bmp"  => LibGPhoto2::GP_MIME_BMP,
      "cr2"  => LibGPhoto2::GP_MIME_CR2,
      "cr3"  => LibGPhoto2::GP_MIME_CR3,
      "crm"  => "video/x-canon-crm",
      "crw"  => LibGPhoto2::GP_MIME_CRW,
      "dcr"  => "image/x-kodak-dcr",
      "dng"  => LibGPhoto2::GP_MIME_DNG,
      "erf"  => "image/x-epson-erf",
      "gif"  => "image/gif",
      "heic" => "image/heic",
      "heif" => "image/heif",
      "hif"  => "image/heif",
      "iiq"  => "image/x-phaseone-iiq",
      "jpeg" => LibGPhoto2::GP_MIME_JPEG,
      "jpg"  => LibGPhoto2::GP_MIME_JPEG,
      "kdc"  => "image/x-kodak-kdc",
      "lrv"  => "video/mp4",
      "m2ts" => LibGPhoto2::GP_MIME_AVCHD,
      "m4a"  => "audio/mp4",
      "mef"  => "image/x-mamiya-mef",
      "mos"  => "image/x-leaf-mos",
      "mov"  => LibGPhoto2::GP_MIME_QUICKTIME,
      "mp3"  => LibGPhoto2::GP_MIME_MP3,
      "mp4"  => "video/mp4",
      "mpeg" => LibGPhoto2::GP_MIME_MPEG,
      "mpg"  => LibGPhoto2::GP_MIME_MPEG,
      # Still images, despite the `video/` of libgphoto2, kept for consistency
      # with the mime type reported by its camera drivers
      "mpo"  => LibGPhoto2::GP_MIME_MPO,
      "mrw"  => "image/x-minolta-mrw",
      "mts"  => LibGPhoto2::GP_MIME_AVCHD,
      "mxf"  => "application/mxf",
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
    private MAGIC_NUMBERS = {
      {Bytes[0xFF, 0xD8, 0xFF], LibGPhoto2::GP_MIME_JPEG},
      {Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], LibGPhoto2::GP_MIME_PNG},
      {"GIF87a".to_slice, "image/gif"},
      {"GIF89a".to_slice, "image/gif"},
      {"II*\0".to_slice, LibGPhoto2::GP_MIME_TIFF},
      {"MM\0*".to_slice, LibGPhoto2::GP_MIME_TIFF},
      # JPEG 2000, as a file (JP2 signature box) and a bare codestream
      {Bytes[0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A], "image/jp2"},
      {Bytes[0xFF, 0x4F, 0xFF, 0x51], "image/x-jp2-codestream"},
      # Short enough to match the data of other formats now and then,
      # which is fine for the previews of unknown mime type only
      {"BM".to_slice, LibGPhoto2::GP_MIME_BMP},
    }

    # Mime types of the ISO base media formats (i.e. `....ftypisom`), by the
    # major brand of their leading `ftyp` box. Other brands, i.e. of CR3
    # (`crx `), are left untold, rather than mistaken for these.
    private FTYP_BRANDS = {
      # HEIF images (and their sequences), HEVC-coded ones being HEIC
      "heic" => "image/heic",
      "heim" => "image/heic",
      "heis" => "image/heic",
      "heix" => "image/heic",
      "hevc" => "image/heic-sequence",
      "hevx" => "image/heic-sequence",
      "mif1" => "image/heif",
      "msf1" => "image/heif-sequence",
      # AVIF images and sequences alike, sharing a single mime type
      "avif" => "image/avif",
      "avis" => "image/avif",
      # MPEG-4 (including 3GPP) and QuickTime videos, and MPEG-4 audio
      "3gp4" => "video/3gpp",
      "3gp5" => "video/3gpp",
      "3gp6" => "video/3gpp",
      "M4A " => "audio/mp4",
      "M4V " => "video/mp4",
      "avc1" => "video/mp4",
      "iso2" => "video/mp4",
      "isom" => "video/mp4",
      "mp41" => "video/mp4",
      "mp42" => "video/mp4",
      "qt  " => LibGPhoto2::GP_MIME_QUICKTIME,
    }

    # Mime types of the Netpbm formats, by the digit following the `P`
    # of their magic number (the plain and raw variants alike).
    private NETPBM_TYPES = {
      '1' => "image/x-portable-bitmap",
      '2' => LibGPhoto2::GP_MIME_PGM,
      '3' => LibGPhoto2::GP_MIME_PPM,
      '4' => "image/x-portable-bitmap",
      '5' => LibGPhoto2::GP_MIME_PGM,
      '6' => LibGPhoto2::GP_MIME_PPM,
    }

    # Valid mime type (`type/subtype`), see RFC 6838, section 4.2.
    private REGEX = /\A[a-z0-9][a-z0-9!#$&^_.+-]*\/[a-z0-9][a-z0-9!#$&^_.+-]*\z/

    # Returns the given mime *type* lowercased and stripped of the parameters
    # (i.e. `; charset=utf-8`), or `nil` if it's empty, unknown (see `UNKNOWN`)
    # or malformed.
    def normalize(type : String) : String?
      type = type.partition(';').first.strip
      # Coming from the camera drivers, it might not even be valid UTF-8,
      # which the regex can't handle, while the mime types are ASCII anyway
      return unless type.ascii_only?

      type = type.downcase
      type if type.matches?(REGEX) && !type.in?(UNKNOWN)
    end

    # Returns `true` if the given mime *type* fits within libgphoto2
    # (see `MAX_BYTESIZE`).
    def fits?(type : String) : Bool
      type.bytesize <= MAX_BYTESIZE
    end

    # Returns the mime type for the given *filename* (or path), based on its
    # extension, or `nil` if it's not one of the file formats used by the
    # cameras (see `EXTENSIONS`).
    def from_filename?(filename : Path | String) : String?
      extension = Path.posix(filename).extension.downcase
      return if extension.size < 2

      EXTENSIONS[extension.lchop]?
    end

    # Returns the mime type of the image formats used for the previews
    # (see `Camera#preview`), as well as of HEIF, AVIF, MPEG-4 and QuickTime,
    # told by the leading bytes of their *data*, or `nil` if it can't be told.
    def from_data?(data : Bytes) : String?
      MAGIC_NUMBERS.each do |magic, type|
        return type if data[0, magic.size]? == magic
      end
      # i.e. `RIFF....WEBP`, with the size of the RIFF chunk in between
      if data[0, 4]? == "RIFF".to_slice && data[8, 4]? == "WEBP".to_slice
        return "image/webp"
      end
      # i.e. `....ftypisom`, with the size of the `ftyp` box first
      if data[4, 4]? == "ftyp".to_slice && (brand = data[8, 4]?)
        return FTYP_BRANDS[String.new(brand)]?
      end
      # i.e. `P6\n640 480\n255\n...`
      if data.size > 2 && data[0] == 'P'.ord && data[2].unsafe_chr.ascii_whitespace?
        NETPBM_TYPES[data[1].unsafe_chr]?
      end
    end
  end
end
