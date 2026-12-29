# Simulates camera driver features not provided by the "Directory Browse"
# driver (configuration, capture, events, ...), by replacing the driver
# functions of an initialized camera with stubs backed by `FakeDriver` state.
module GPhoto2::FakeDriver
  extend self

  # Configuration widget definition.
  record Setting,
    type : CameraWidget::Type,
    value : String = "",
    choices : Array(String) = [] of String,
    readonly : Bool = false,
    # Label of the widget, its name when `nil`.
    label : String? = nil,
    # Minimum, maximum and increment of the range widgets.
    range : {Float32, Float32, Float32}? = nil

  # Event definition, *path* is used for file/folder events.
  record FakeEvent,
    type : CameraEvent::Type,
    path : String? = nil,
    # Whether to leave the event data untouched (allowed by libgphoto2).
    untouched_data : Bool = false,
    # Whether to leave the event type untouched.
    untouched_type : Bool = false

  class_getter settings = {} of String => Setting
  class_getter events = Deque(FakeEvent).new
  # Path of the captured file, `nil` leaves it untouched.
  class_property capture_path : String? = "/DCIM/a.jpg"
  class_property preview_data = "preview"
  # Mime type of the preview data, unknown when `nil`.
  class_property preview_mime_type : String? = nil
  # Text returned by the info functions, `nil` leaves it untouched.
  class_property text : String? = "fake text"
  class_property? fail_set_config = false
  # Whether `get_config` (and `get_single_config`) leaves the widget untouched (and so unset).
  class_property? config_untouched = false
  # Whether just `get_single_config` leaves the widget untouched, reporting
  # success regardless (like the PTP driver, when failed to read the value).
  class_property? single_config_untouched = false
  # Whether the section holding the settings is read-only.
  class_property? section_readonly = false
  # Number of the upcoming `get_single_config` calls to fail.
  class_property single_config_failures = 0
  # Error code returned by the failing `get_single_config` calls.
  class_property single_config_error = LibGPhoto2::GP_ERROR_CAMERA_BUSY
  # Number of the upcoming `set_config` calls to fail.
  class_property set_config_failures = 0
  # Error code returned by the failing `set_config` calls.
  class_property set_config_error = LibGPhoto2::GP_ERROR_IO
  # Name of the setting failing to be saved, which (like Canon EOS cameras
  # in the PTP driver) gets its flag cleared and stops saving the rest.
  class_property failing_setting : String? = nil
  # Called after the configuration has been saved, i.e. to simulate the camera
  # adjusting the other settings.
  class_property after_set_config : Proc(Nil)? = nil
  # Called before reading the configuration, or a single setting, i.e.
  # to simulate the driver caching them.
  class_property before_get_config : Proc(Nil)? = nil
  class_getter calls = Hash(Symbol, Int32).new(0)
  # Timeout (in milliseconds) received by the last `wait_for_event` call.
  class_property last_timeout : Int32?

  def reset : Nil
    settings.clear
    events.clear
    calls.clear

    self.capture_path = "/DCIM/a.jpg"
    self.preview_data = "preview"
    self.preview_mime_type = nil
    self.text = "fake text"
    self.fail_set_config = false
    self.config_untouched = false
    self.single_config_untouched = false
    self.section_readonly = false
    self.single_config_failures = 0
    self.single_config_error = LibGPhoto2::GP_ERROR_CAMERA_BUSY
    self.set_config_failures = 0
    self.set_config_error = LibGPhoto2::GP_ERROR_IO
    self.failing_setting = nil
    self.after_set_config = nil
    self.before_get_config = nil
    # Don't slow down the specs
    Camera::Configuration.await_interval = 1.millisecond
    self.last_timeout = nil
  end

  # Installs stubs on the given *camera*.
  def install(camera : Camera) : Nil
    # Make sure the driver is initialized, so it doesn't override our stubs.
    camera.filesystem.folders

    functions = camera.wrapped.functions
    funcs = functions.value

    funcs.get_config = ->(_camera : LibGPhoto2::Camera*, window : LibGPhoto2::CameraWidget**, context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:get_config] += 1
      FakeDriver.before_get_config.try(&.call)
      # Gives the callbacks (see `Context#idle_callback`) a chance to run
      LibGPhoto2.gp_context_idle(context)
      window.value = FakeDriver.build_window unless FakeDriver.config_untouched?
      LibGPhoto2::GP_OK
    }

    funcs.get_single_config = ->(_camera : LibGPhoto2::Camera*, name : LibC::Char*, widget : LibGPhoto2::CameraWidget**, context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:get_single_config] += 1
      FakeDriver.before_get_config.try(&.call)
      # Gives the callbacks (see `Context#idle_callback`) a chance to run
      LibGPhoto2.gp_context_idle(context)
      if FakeDriver.single_config_failures > 0
        FakeDriver.single_config_failures -= 1
        FakeDriver.single_config_error
      elsif FakeDriver.single_config_untouched?
        LibGPhoto2::GP_OK
      elsif setting = FakeDriver.settings[String.new(name)]?
        widget.value = FakeDriver.build_widget(String.new(name), setting) unless FakeDriver.config_untouched?
        LibGPhoto2::GP_OK
      else
        # Like the actual drivers (i.e. PTP), for the unknown settings
        LibGPhoto2::GP_ERROR_BAD_PARAMETERS
      end
    }

    funcs.set_config = ->(_camera : LibGPhoto2::Camera*, window : LibGPhoto2::CameraWidget*, _context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:set_config] += 1
      if FakeDriver.fail_set_config?
        LibGPhoto2::GP_ERROR_IO
      elsif FakeDriver.set_config_failures > 0
        FakeDriver.set_config_failures -= 1
        FakeDriver.set_config_error
      else
        FakeDriver.store_window(window).tap { FakeDriver.after_set_config.try(&.call) }
      end
    }

    funcs.capture = ->(_camera : LibGPhoto2::Camera*, _type : LibGPhoto2::CameraCaptureType, path : LibGPhoto2::CameraFilePath*, _context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:capture] += 1
      if capture_path = FakeDriver.capture_path
        path.value = FakeDriver.build_path(capture_path)
      end
      LibGPhoto2::GP_OK
    }

    funcs.trigger_capture = ->(_camera : LibGPhoto2::Camera*, _context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:trigger_capture] += 1
      LibGPhoto2::GP_OK
    }

    funcs.capture_preview = ->(_camera : LibGPhoto2::Camera*, file : LibGPhoto2::CameraFile*, _context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:capture_preview] += 1
      data = FakeDriver.preview_data
      buffer = LibC.malloc(data.bytesize).as(UInt8*)
      buffer.copy_from(data.to_unsafe, data.bytesize)
      if mime_type = FakeDriver.preview_mime_type
        LibGPhoto2.gp_file_set_mime_type(file, mime_type)
      end
      LibGPhoto2.gp_file_set_data_and_size(file, buffer, data.bytesize)
    }

    funcs.wait_for_event = ->(_camera : LibGPhoto2::Camera*, timeout : LibC::Int, type : LibGPhoto2::CameraEventType*, data : Void**, context : LibGPhoto2::GPContext*) {
      FakeDriver.calls[:wait_for_event] += 1
      # Gives the callbacks (see `Context#idle_callback`) a chance to run
      LibGPhoto2.gp_context_idle(context)
      FakeDriver.last_timeout = timeout
      event = FakeDriver.events.shift? || FakeEvent.new(:timeout)
      type.value = event.type unless event.untouched_type
      unless event.untouched_data
        data.value =
          if path = event.path
            ptr = LibC.malloc(sizeof(LibGPhoto2::CameraFilePath)).as(LibGPhoto2::CameraFilePath*)
            ptr.value = FakeDriver.build_path(path)
            ptr.as(Void*)
          else
            Pointer(Void).null
          end
      end
      LibGPhoto2::GP_OK
    }

    {% for name in %w[summary manual about] %}
      funcs.{{ name.id }} = ->(_camera : LibGPhoto2::Camera*, text : LibGPhoto2::CameraText*, _context : LibGPhoto2::GPContext*) {
        FakeDriver.write_text(text)
        LibGPhoto2::GP_OK
      }
    {% end %}

    functions.value = funcs
  end

  # :nodoc:
  def build_window : LibGPhoto2::CameraWidget*
    LibGPhoto2.gp_widget_new(CameraWidget::Type::Window, "Camera", out window)
    LibGPhoto2.gp_widget_set_name(window, "main")
    LibGPhoto2.gp_widget_new(CameraWidget::Type::Section, "Settings", out section)
    LibGPhoto2.gp_widget_set_name(section, "settings")
    LibGPhoto2.gp_widget_set_readonly(section, section_readonly? ? 1 : 0)
    LibGPhoto2.gp_widget_append(window, section)

    settings.each do |name, setting|
      LibGPhoto2.gp_widget_append(section, build_widget(name, setting))
    end
    window
  end

  # :nodoc:
  def build_widget(name : String, setting : Setting) : LibGPhoto2::CameraWidget*
    LibGPhoto2.gp_widget_new(setting.type, setting.label || name, out widget)
    LibGPhoto2.gp_widget_set_name(widget, name)
    LibGPhoto2.gp_widget_set_readonly(widget, setting.readonly ? 1 : 0)
    setting.choices.each do |choice|
      LibGPhoto2.gp_widget_add_choice(widget, choice)
    end
    if range = setting.range
      LibGPhoto2.gp_widget_set_range(widget, *range)
    end
    CameraWidget.factory(widget, owned: false).value = setting.value unless setting.value.empty?
    LibGPhoto2.gp_widget_set_changed(widget, 0)
    widget
  end

  # :nodoc:
  #
  # NOTE: Like the actual drivers (i.e. PTP), it saves only the widgets
  # flagged as changed by libgphoto2, clearing the flag afterwards.
  def store_window(window : LibGPhoto2::CameraWidget*) : Int32
    CameraWidget.factory(window, owned: false).flatten.each do |name, widget|
      next unless setting = settings[name]?
      next if setting.readonly
      next if LibGPhoto2.gp_widget_changed(widget).zero?

      LibGPhoto2.gp_widget_set_changed(widget, 0)
      return LibGPhoto2::GP_ERROR_IO if name == failing_setting

      settings[name] = setting.copy_with(value: raw_value(widget))
    end
    LibGPhoto2::GP_OK
  end

  private def raw_value(widget) : String
    case widget
    when CameraWidget::Date
      # Stored in a format accepted by `Date#value=` (see `#build_window`)
      widget.value.as(Time).to_rfc3339
    else
      widget.raw_value.to_s
    end
  end

  # :nodoc:
  def build_path(path : String) : LibGPhoto2::CameraFilePath
    # Split at the last separator, so that i.e. "/DCIM/" gives an empty name
    if index = path.rindex('/')
      folder, name = path[0, index].presence || "/", path[(index + 1)..]
    else
      folder, name = "/", path
    end

    file_path = LibGPhoto2::CameraFilePath.new

    # Both fields are fixed-size, null-terminated strings. Since it's called
    # from within the stubbed C functions, raising is not an option.
    if name.bytesize >= file_path.name.size || folder.bytesize >= file_path.folder.size
      abort "FakeDriver: path too long: #{path.inspect}"
    end

    file_path.name.to_unsafe.copy_from(name.to_unsafe, name.bytesize)
    file_path.folder.to_unsafe.copy_from(folder.to_unsafe, folder.bytesize)
    file_path
  end

  # :nodoc:
  def write_text(text : LibGPhoto2::CameraText*) : Nil
    return unless value = self.text

    # The text is a fixed-size, null-terminated string. Since it's called
    # from within the stubbed C functions, raising is not an option.
    if value.bytesize >= sizeof(LibGPhoto2::CameraText)
      abort "FakeDriver: text too long (#{value.bytesize} bytes)"
    end

    # `text` is the only field of the struct
    buffer = text.as(LibC::Char*)
    buffer.copy_from(value.to_unsafe, value.bytesize)
    buffer[value.bytesize] = 0_u8
  end
end

module GPhoto2::SpecHelpers
  # Yields a camera with stubbed driver functions (see `FakeDriver`).
  # Stores a file with the given *data* at *path* in the filesystem cache
  # of the *camera* only, like PTP cameras do with the files captured to
  # their internal RAM (under `/`, see `Camera#capture`).
  #
  # NOTE: The cache gets emptied by `Camera#filesystem_reset`, like when
  # libgphoto2 evicts the file to make room for the newer ones.
  def cache_file(camera : Camera, path : String, data : String) : Nil
    folder, name = File.dirname(path), File.basename(path)
    fs = camera.wrapped.fs

    GPhoto2.check! LibGPhoto2.gp_file_new(out file)
    begin
      # Taken over (and freed) by libgphoto2
      buffer = LibC.malloc(data.bytesize).as(UInt8*)
      buffer.copy_from(data.to_unsafe, data.bytesize)
      GPhoto2.check! LibGPhoto2.gp_file_set_data_and_size(file, buffer, data.bytesize)

      GPhoto2.check! LibGPhoto2.gp_filesystem_append(fs, folder, name, camera.context)
      GPhoto2.check! LibGPhoto2.gp_filesystem_set_file_noop(fs, folder, name, LibGPhoto2::CameraFileType::Normal, file, camera.context)
    ensure
      # The cache holds its own reference
      LibGPhoto2.gp_file_unref(file)
    end
  end

  def with_fake_camera(&)
    FakeDriver.reset

    with_directory_camera do |camera, dir|
      FakeDriver.install(camera)
      yield camera, dir
    end
  end
end
