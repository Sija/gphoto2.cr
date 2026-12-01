# Allows replacing the filesystem functions of an initialized camera,
# in order to simulate driver features not provided by
# the "Directory Browse" driver (i.e. partial file reads).
module GPhoto2::SpecHelpers
  # Data served by the stubbed filesystem functions.
  class StubbedFile
    getter data : Bytes
    getter reported_size : UInt64?
    getter reported_type : String?
    getter info_error : Int32?
    getter max_read_size : UInt64?
    getter unsupported_from : UInt64?
    getter error : Int32
    getter over_read : UInt64
    # Number of times the file has been downloaded as a whole.
    property downloads = 0
    # Number of the partial reads of the file.
    property reads = 0
    # Number of the file info lookups.
    property info_lookups = 0

    def initialize(@data, @reported_size, @reported_type, @info_error, @max_read_size, @unsupported_from, @error, @over_read)
    end
  end

  # Makes *camera* serve partial reads of any file from *data*.
  #
  # When *reported_size* is given, it's reported as the file size
  # (see `CameraFile#info`), along with *reported_type* as its mime type
  # (if given), otherwise file info is not available. When *info_error*
  # is given, looking up the file info fails with it instead. The lookups
  # are counted by `StubbedFile#info_lookups` of the returned stub.
  #
  # When *max_read_size* is given, reads return at most that many
  # bytes, even when more were requested and are available.
  #
  # When *unsupported_from* is given, reads starting at that offset
  # (or past it) fail with *error* (as not supported by default),
  # like with some PTP cameras.
  #
  # When *over_read* is given, reads report that many bytes more than
  # requested, like with buggy camera drivers.
  #
  # Files are served as a whole (see `CameraFile#data`) from *data* as well,
  # counted by `StubbedFile#downloads` of the returned stub. Deleting them
  # succeeds, without touching *data*.
  def stub_file_read(camera : Camera, data : Bytes, reported_size : UInt64? = nil, reported_type : String? = nil, info_error : Int32? = nil, max_read_size : UInt64? = nil, unsupported_from : UInt64? = nil, error : Int32 = LibGPhoto2::GP_ERROR_NOT_SUPPORTED, over_read : UInt64 = 0) : StubbedFile
    # Make sure the driver is initialized, so it doesn't override our functions.
    # Listing the files also makes them known to the filesystem cache.
    (camera / "DCIM").files

    funcs = LibGPhoto2::CameraFilesystemFuncs.new

    if reported_size || info_error
      funcs.get_info_func = ->(_fs : LibGPhoto2::CameraFilesystem*, _folder : LibC::Char*, _file : LibC::Char*, info : LibGPhoto2::CameraFileInfo*, user_data : Void*, _context : LibGPhoto2::GPContext*) {
        stub = Box(StubbedFile).unbox(user_data)
        stub.info_lookups += 1
        if code = stub.info_error
          code
        else
          file_info = LibGPhoto2::CameraFileInfoFile.new

          # Without mtime, libgphoto2 would try to read it from the EXIF
          # data, using the (not stubbed) get_file_func
          file_info.fields = LibGPhoto2::CameraFileInfoFields.flags(Size, Mtime)
          file_info.size = stub.reported_size.not_nil!
          if type = stub.reported_type
            file_info.fields |= LibGPhoto2::CameraFileInfoFields::Type
            chars = file_info.type
            chars.to_slice.fill(0).copy_from(type.to_slice)
            file_info.type = chars
          end

          info.value = LibGPhoto2::CameraFileInfo.new(file: file_info)
          LibGPhoto2::GP_OK
        end
      }
    end

    funcs.read_file_func = ->(_fs : LibGPhoto2::CameraFilesystem*, _folder : LibC::Char*, _file : LibC::Char*, _type : LibGPhoto2::CameraFileType, offset : LibC::UInt64T, buf : LibC::Char*, size : LibC::UInt64T*, user_data : Void*, context : LibGPhoto2::GPContext*) {
      # Gives the callbacks (see `Context#idle_callback`) a chance to run
      LibGPhoto2.gp_context_idle(context)

      file = Box(StubbedFile).unbox(user_data)
      file.reads += 1
      if (limit = file.unsupported_from) && offset >= limit
        LibGPhoto2.gp_context_error(context, "Reading failed")
        file.error
      else
        bytes = file.data
        offset = Math.min(offset, bytes.size.to_u64)
        count = Math.min(size.value, bytes.size.to_u64 - offset)
        count = Math.min(count, file.max_read_size || count)
        buf.copy_from(bytes.to_unsafe + offset, count)
        # Reported as more than requested, rather than read
        size.value = file.over_read.zero? ? count : size.value + file.over_read
        LibGPhoto2::GP_OK
      end
    }

    funcs.get_file_func = ->(_fs : LibGPhoto2::CameraFilesystem*, _folder : LibC::Char*, _file : LibC::Char*, _type : LibGPhoto2::CameraFileType, camera_file : LibGPhoto2::CameraFile*, user_data : Void*, _context : LibGPhoto2::GPContext*) {
      file = Box(StubbedFile).unbox(user_data)
      file.downloads += 1
      bytes = file.data
      # Taken over (and freed) by libgphoto2
      buffer = LibC.malloc(bytes.size).as(UInt8*)
      buffer.copy_from(bytes.to_unsafe, bytes.size)
      LibGPhoto2.gp_file_set_data_and_size(camera_file, buffer, bytes.size)
    }

    # Pretends to delete the file, which is gone from the listing then
    funcs.del_file_func = ->(_fs : LibGPhoto2::CameraFilesystem*, _folder : LibC::Char*, _file : LibC::Char*, _user_data : Void*, _context : LibGPhoto2::GPContext*) {
      LibGPhoto2::GP_OK
    }

    stub = StubbedFile.new(data, reported_size, reported_type, info_error, max_read_size, unsupported_from, error, over_read)
    box = Box.box(stub)
    STUBS << box

    GPhoto2.check! \
      LibGPhoto2.gp_filesystem_set_funcs(camera.wrapped.fs, pointerof(funcs), box)
    stub
  end

  # Files uploaded to the stubbed filesystem (see `#stub_file_put`).
  class StubbedUploads
    # The type and the mime type of each uploaded file.
    getter files = [] of {CameraFile::Type, String}
  end

  # Makes *camera* record the files uploaded to it (see `CameraFolder#put`),
  # instead of storing them.
  def stub_file_put(camera : Camera) : StubbedUploads
    # Make sure the driver is initialized, so it doesn't override our functions.
    # Listing the files also makes them known to the filesystem cache.
    (camera / "DCIM").files

    funcs = LibGPhoto2::CameraFilesystemFuncs.new
    funcs.put_file_func = ->(_fs : LibGPhoto2::CameraFilesystem*, _folder : LibC::Char*, _name : LibC::Char*, type : LibGPhoto2::CameraFileType, file : LibGPhoto2::CameraFile*, user_data : Void*, _context : LibGPhoto2::GPContext*) {
      uploads = Box(StubbedUploads).unbox(user_data)
      LibGPhoto2.gp_file_get_mime_type(file, out mime_type)
      uploads.files << {type, String.new(mime_type)}
      LibGPhoto2::GP_OK
    }

    uploads = StubbedUploads.new
    box = Box.box(uploads)
    STUBS << box

    GPhoto2.check! \
      LibGPhoto2.gp_filesystem_set_funcs(camera.wrapped.fs, pointerof(funcs), box)
    uploads
  end

  # Keeps the boxed data from being garbage-collected.
  STUBS = [] of Void*
end
