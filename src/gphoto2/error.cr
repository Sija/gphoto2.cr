module GPhoto2
  # Base class of the exceptions specific to the shard (others, such as
  # `ArgumentError` for the invalid use of the API, are raised as well).
  class Exception < ::Exception
  end

  # Raised for the invalid values given by the caller, i.e. the setting values
  # (see `CameraWidget::Base#value=`), or the file and folder names (see
  # `CameraFolder#mkdir`), as opposed to the `ArgumentError`s, raised
  # for the invalid use of the API.
  class InvalidValueError < Exception
    # Creates an error with the given *message* (or a generic one, if `nil`),
    # and the *cause* (i.e. the `ArgumentError` raised by the standard library).
    def initialize(message : String? = nil, cause : ::Exception? = nil)
      super(message || "Invalid value", cause)
    end
  end

  # Base class of the errors concerning a single setting of the camera
  # configuration (see `Camera::Configuration`), so that they can be
  # rescued together.
  #
  # ```
  # begin
  #   camera[:iso] = 800
  # rescue ex : GPhoto2::SettingError
  #   puts "Can't set #{ex.setting_name}: #{ex.message}"
  # end
  # ```
  abstract class SettingError < Exception
    # Returns the name of the setting.
    getter setting_name : String

    # Creates an error with the given *message*, for the setting
    # of the given *setting_name*.
    def initialize(@setting_name : String, message : String)
      super(message)
    end
  end

  # Raised for the settings not found in the camera configuration
  # (see `Camera::Configuration#[]`).
  class UnknownSettingError < SettingError
    # Creates an error for the setting of the given *setting_name*.
    def initialize(setting_name : String)
      super(setting_name, "Unknown setting: #{setting_name}")
    end
  end

  # Raised for an attempt to update a read-only setting
  # (see `CameraWidget::Base#readonly?`).
  class ReadOnlySettingError < SettingError
    # Creates an error for the setting of the given *setting_name*.
    def initialize(setting_name : String)
      super(setting_name, "Setting is read-only: #{setting_name}")
    end
  end

  # Raised for an attempt to read or update the value of a setting having
  # none (see `CameraWidget::Base#has_value?`), i.e. `CameraWidget::Window`,
  # `CameraWidget::Section` or `CameraWidget::Button`.
  class ValuelessSettingError < SettingError
    # Creates an error for the setting of the given *setting_name*.
    def initialize(setting_name : String)
      super(setting_name, "Setting has no value: #{setting_name}")
    end
  end

  # Raised for the range settings having too many choices to be listed
  # (see `CameraWidget::Range#choices`), whose `#range` and `#step`
  # should be used instead.
  class TooManyChoicesError < SettingError
    # Creates an error for the setting of the given *setting_name*.
    def initialize(setting_name : String)
      super(setting_name, "Setting has too many choices: #{setting_name}")
    end
  end

  # Raised for the operations on the objects which have been closed already
  # (i.e. `CameraWidget::Base#close`), or have never been initialized.
  class ClosedError < Exception
  end

  # Raised for the operations not allowed on the root folder
  # (see `CameraFolder#delete`).
  class RootFolderError < Exception
  end

  # Raised for the operations requiring a file stored on the camera,
  # attempted on a preview file, which isn't (see `CameraFile#preview?`),
  # i.e. `CameraFile#delete` or `CameraFile#info`.
  class PreviewFileError < Exception
  end

  # Raised when no cameras are detected (see `Camera.first`).
  class NoDevicesError < Exception
    # Creates an error with the default message.
    def initialize
      super("No devices detected")
    end
  end

  # Raised when a libgphoto2 call fails, carrying its error `#result`.
  #
  # NOTE: The errors detected by the shard itself, before calling libgphoto2,
  # are raised as the other `GPhoto2::Exception`s, i.e. `InvalidValueError`
  # or `SettingError`.
  class Error < Exception
    # Returns the libgphoto2 error code as `Result` (i.e. `Result::IO`).
    #
    # ```
    # rescue ex : GPhoto2::Error
    #   retry if ex.result.camera_busy?
    # ```
    getter result : Result

    # Returns the libgphoto2 error code (i.e. `LibGPhoto2::GP_ERROR_IO`),
    # see `#result` for checking it.
    def code : Int32
      result.value
    end

    # Builds a new error from a GPhoto2 error code, with the message
    # describing it (see `Result#description`).
    def self.from_code(result : Result) : Error
      new(result.description, result)
    end

    # :ditto:
    def self.from_code(code : Int32) : Error
      from_code(Result.new(code))
    end

    # Creates an error with the given *message* and libgphoto2 error *result*.
    def initialize(message : String?, @result : Result)
      super(message)
    end

    # Creates an error with the given *message* and libgphoto2 error *code*.
    def initialize(message : String?, code : Int32)
      initialize(message, Result.new(code))
    end

    # Returns the message followed by the error code, i.e. `I/O problem (-7)`.
    def to_s(io : IO)
      if message = self.message.presence
        io << message << ' '
      end
      io << '(' << code << ')'
    end
  end
end
