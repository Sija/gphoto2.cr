module GPhoto2
  # Represents the libgphoto2 result codes (`LibGPhoto2::GP_OK` and
  # `LibGPhoto2::GP_ERROR_*`), named after them, without the `GP_ERROR_`
  # prefix (see `Error#result`).
  #
  # ```
  # GPhoto2::Result.new(LibGPhoto2::GP_ERROR_CAMERA_BUSY).camera_busy? # => true
  # ```
  #
  # NOTE: Camera drivers might return codes of their own, not represented
  # by any of the members (i.e. `GPhoto2::Result.new(-1000)`), for which all
  # of the predicates return `false`, except for `#failure?`.
  enum Result
    OK = LibGPhoto2::GP_OK

    # The generic error, so `#error?` returns `true` only for this one,
    # rather than for any error (see `#failure?`).
    ERROR = LibGPhoto2::GP_ERROR

    BAD_PARAMETERS       = LibGPhoto2::GP_ERROR_BAD_PARAMETERS
    NO_MEMORY            = LibGPhoto2::GP_ERROR_NO_MEMORY
    LIBRARY              = LibGPhoto2::GP_ERROR_LIBRARY
    UNKNOWN_PORT         = LibGPhoto2::GP_ERROR_UNKNOWN_PORT
    NOT_SUPPORTED        = LibGPhoto2::GP_ERROR_NOT_SUPPORTED
    IO                   = LibGPhoto2::GP_ERROR_IO
    FIXED_LIMIT_EXCEEDED = LibGPhoto2::GP_ERROR_FIXED_LIMIT_EXCEEDED
    TIMEOUT              = LibGPhoto2::GP_ERROR_TIMEOUT
    IO_SUPPORTED_SERIAL  = LibGPhoto2::GP_ERROR_IO_SUPPORTED_SERIAL
    IO_SUPPORTED_USB     = LibGPhoto2::GP_ERROR_IO_SUPPORTED_USB
    IO_INIT              = LibGPhoto2::GP_ERROR_IO_INIT
    IO_READ              = LibGPhoto2::GP_ERROR_IO_READ
    IO_WRITE             = LibGPhoto2::GP_ERROR_IO_WRITE
    IO_UPDATE            = LibGPhoto2::GP_ERROR_IO_UPDATE
    IO_SERIAL_SPEED      = LibGPhoto2::GP_ERROR_IO_SERIAL_SPEED
    IO_USB_CLEAR_HALT    = LibGPhoto2::GP_ERROR_IO_USB_CLEAR_HALT
    IO_USB_FIND          = LibGPhoto2::GP_ERROR_IO_USB_FIND
    IO_USB_CLAIM         = LibGPhoto2::GP_ERROR_IO_USB_CLAIM
    IO_LOCK              = LibGPhoto2::GP_ERROR_IO_LOCK
    HAL                  = LibGPhoto2::GP_ERROR_HAL

    CORRUPTED_DATA      = LibGPhoto2::GP_ERROR_CORRUPTED_DATA
    FILE_EXISTS         = LibGPhoto2::GP_ERROR_FILE_EXISTS
    MODEL_NOT_FOUND     = LibGPhoto2::GP_ERROR_MODEL_NOT_FOUND
    DIRECTORY_NOT_FOUND = LibGPhoto2::GP_ERROR_DIRECTORY_NOT_FOUND
    FILE_NOT_FOUND      = LibGPhoto2::GP_ERROR_FILE_NOT_FOUND
    DIRECTORY_EXISTS    = LibGPhoto2::GP_ERROR_DIRECTORY_EXISTS
    CAMERA_BUSY         = LibGPhoto2::GP_ERROR_CAMERA_BUSY
    PATH_NOT_ABSOLUTE   = LibGPhoto2::GP_ERROR_PATH_NOT_ABSOLUTE
    CANCEL              = LibGPhoto2::GP_ERROR_CANCEL
    CAMERA_ERROR        = LibGPhoto2::GP_ERROR_CAMERA_ERROR
    OS_FAILURE          = LibGPhoto2::GP_ERROR_OS_FAILURE
    NO_SPACE            = LibGPhoto2::GP_ERROR_NO_SPACE

    # Returns `true` for any error (i.e. a negative code), the same way
    # as `GPhoto2.check?` (unlike `#error?`, returning `true` for the
    # generic `ERROR` only).
    #
    # NOTE: Some of the libgphoto2 calls return a non-negative value
    # (i.e. a count) on success, for which `#ok?` returns `false`.
    def failure? : Bool
      value.negative?
    end

    # Returns `true` for a file or directory not found
    # (`FILE_NOT_FOUND` or `DIRECTORY_NOT_FOUND`).
    #
    # NOTE: `MODEL_NOT_FOUND` stands for an unknown camera model instead.
    def not_found? : Bool
      file_not_found? || directory_not_found?
    end

    # Returns `true` for a file or directory already existing
    # (`FILE_EXISTS` or `DIRECTORY_EXISTS`).
    def already_exists? : Bool
      file_exists? || directory_exists?
    end

    # Returns `true` for a device claimed by another process (`IO_USB_CLAIM`
    # or `IO_LOCK`), i.e. `PTPCamera` on macOS.
    def device_claimed? : Bool
      io_usb_claim? || io_lock?
    end

    # Returns the description of the result code, as given by libgphoto2
    # (see `GPhoto2.result_as_string`).
    def description : String
      GPhoto2.result_as_string(value)
    end
  end
end
