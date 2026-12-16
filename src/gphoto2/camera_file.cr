require "./struct"

module GPhoto2
  # Represents a file stored on the camera (or one captured as a preview,
  # see `Camera#preview`).
  #
  # ```
  # file = camera.blob("/store_00010001/DCIM/100D5100/DSC_0001.JPG")
  # file.save("photo.jpg")
  # ```
  class CameraFile
    include GPhoto2::Struct(LibGPhoto2::CameraFile)

    # Type of the file data (i.e. its preview, or the file itself).
    alias Type = LibGPhoto2::CameraFileType

    # The mime type of the new files, as set by the libgphoto2.
    DEFAULT_MIME_TYPE = "unknown/unknown"

    # The mime types used by the libgphoto2 (and its camera drivers)
    # for the data of unknown type.
    UNKNOWN_MIME_TYPES = {
      DEFAULT_MIME_TYPE,
      LibGPhoto2::GP_MIME_UNKNOWN,
      "application/x-unknown",
    }

    # Size of the buffer holding the mime type within libgphoto2
    # (including the terminating null byte).
    private MAX_MIME_TYPE_SIZE = 64

    # Name of the preview files, used when the mime type of their data
    # is unknown (otherwise named after it, i.e. `capture_preview.ppm`).
    PREVIEW_FILENAME = "capture_preview.jpg"

    # Initial buffer size used in `#read`.
    BUFFER_SIZE = 256 * 1024

    # Maximum size of a chunk requested from the camera at once by `#read`
    # and `#write_to`, the same as used by libgphoto2 itself for reading
    # files in chunks (i.e. in its PTP driver). Larger chunks mean fewer
    # round trips, while some cameras might not handle these too large.
    CHUNK_SIZE = 1024 * 1024

    # Maximum size of a file (or of a range of it) read by `#read`,
    # since `Bytes` can't hold more than `Int32::MAX` bytes.
    private MAX_READ_SIZE = Int32::MAX

    # Maximum size of a single chunk written by `#write_to`, since `Bytes`
    # can't hold more than `Int32::MAX` bytes.
    private MAX_SLICE_SIZE = Int32::MAX

    # Maximum buffer size allocated upfront in `#read`, based on the file
    # size reported by the camera, which might be bogus (i.e. `0xFFFFFFFF`).
    MAX_PREALLOCATED_SIZE = 64 * 1024 * 1024

    # Returns file path.
    getter path : Path

    protected getter camera : Camera
    protected delegate :context,
      to: @camera

    # Returns `true` if file is a preview (see `Camera#preview`).
    getter? preview : Bool = false

    # :nodoc:
    #
    # Names the preview after the name given to it by libgphoto2, which
    # reflects the mime type of its data (i.e. `capture_preview.ppm`),
    # keeping `PREVIEW_FILENAME` when the mime type is unknown.
    protected def adopt_preview_name : Nil
      return unless preview?

      GPhoto2.check! \
        LibGPhoto2.gp_file_get_name(self, out name_ptr)
      return if name_ptr.null?

      name = Path.posix(String.new(name_ptr))
      @path = name unless name.extension.empty?
    end

    # :nodoc:
    #
    # Downloads the captured file right away, if it's placed under `/`.
    #
    # That's where the camera drivers place the captured files not stored on
    # the camera, which are kept by libgphoto2 in its filesystem cache only:
    # the ones captured to the internal RAM of PTP cameras (i.e. Canon EOS,
    # with `capturetarget` set to `Internal RAM`, unlike the stored ones,
    # placed under i.e. `/store_00010001/...`), as well as the ones captured
    # by the `pentax` and `lumix` drivers. The cache holds a couple of files
    # at most (2 by default, see the `cached-images` setting in
    # `~/.gphoto/settings`), so they'd be gone after capturing a few more.
    # Getting them from the cache takes no camera I/O.
    #
    # NOTE: Drivers of the cameras with a flat filesystem (i.e. `ricoh`,
    # `spca50x`, `sipix`) place the captured files under `/` too, while these
    # are stored on the camera. They get downloaded right away as well, which
    # makes no difference other than the timing, since none of these drivers
    # supports reading files in chunks (see `#write_to`) anyway.
    protected def keep_unstored : Nil
      return if preview? || @data_and_size || @path.dirname != "/"
      data_and_size
      @unstored = true
    rescue ex : GPhoto2::Error
      # Cancellation (see `Context#cancel_callback`) must not go unnoticed
      raise ex if ex.result.cancel?
      # Otherwise it's left to be downloaded later on, as any other file,
      # since it might be stored on the camera after all
    end

    # Whether the file has been downloaded by `#keep_unstored`, and so (most
    # likely) can't be read from the camera in chunks.
    #
    # NOTE: Not judged by the path alone, since files stored under `/` might
    # be read in chunks just fine (i.e. the root of the memory card, for CHDK).
    protected getter? unstored = false

    # Relative *path* is resolved from the root folder.
    #
    # Raises `InvalidValueError` if *path* points to a folder, rather than
    # a file (i.e. it's empty, ends with `/`, `.` or `..`), or contains
    # a null byte, which can't be passed to libgphoto2.
    #
    # NOTE: Memory is allocated lazily, on first access to `#ptr`.
    def initialize(@camera, path : Path | String)
      if path.to_s.includes?('\0') || GPhoto2.folder_path?(path)
        raise InvalidValueError.new("Invalid file path: #{path.to_s.inspect}")
      end
      @path = GPhoto2.absolute_path(path)
    end

    # Creates a preview file, which isn't stored on the camera.
    #
    # NOTE: Memory is allocated lazily, on first access to `#ptr`.
    def initialize(@camera)
      @path = Path.posix(PREVIEW_FILENAME)
      @preview = true
    end

    # Compares files by their camera and `#path`.
    #
    # NOTE: Previews (see `#preview?`) aren't stored on the camera, but carry
    # data of their own instead, so each of them is equal only to itself.
    def ==(other : self) : Bool
      return true if same?(other)
      return false if preview? || other.preview?

      @camera == other.camera && @path == other.path
    end

    # :ditto:
    def hash(hasher)
      return object_id.hash(hasher) if preview?

      hasher = @camera.hash(hasher)
      hasher = @path.hash(hasher)
      hasher
    end

    # Returns file `#path`.
    def to_s(io : IO) : Nil
      io << @path
    end

    # Returns the file `#path` (and whether it's a preview), i.e.
    # `#<GPhoto2::CameraFile path="/DCIM/DSC_0001.JPG">`.
    def inspect(io : IO) : Nil
      io << "#<" << self.class.name << " path=" << @path.to_s.inspect
      io << " preview" if preview?
      io << '>'
    end

    # :ditto:
    def pretty_print(pp) : Nil
      pp.text inspect
    end

    # Returns file name.
    def name
      @path.basename
    end

    # Returns path of the folder containing the file.
    def folder
      @path.dirname
    end

    # Returns the wrapped pointer, allocating it if needed.
    def ptr : LibGPhoto2::CameraFile*
      new unless ptr?
      super
    end

    # Finalizes object by freeing allocated memory.
    def finalize
      close
    end

    # NOTE: frees allocated memory.
    def close : Nil
      free if ptr?
    end

    # Saves file `#data` at given *path*, defaulting to file `#name`
    # in the current working directory.
    #
    # When *path* points to an existing directory (or ends with a path
    # separator), the file is saved inside of it, under its `#name`.
    #
    # NOTE: An existing file is overwritten only once the whole file has
    # been downloaded, while a new one is written as the data is read from
    # the camera (see `#write_to`) into a temporary file, which is renamed
    # to *path* once done, or removed if that fails.
    def save(path : Path | String = name) : Nil
      path = Path[path] if path.is_a?(String)
      path /= name if path.ends_with_separator? || Dir.exists?(path)

      # NOTE: Symlinks (even the broken ones) are existing files too,
      # which must not be removed on failure
      if File.exists?(path) || File.symlink?(path)
        # Download the data first, so that a failed download
        # doesn't leave an existing file truncated
        data
        File.open(path, "w") { |file| write_to(file) }
      else
        # There's nothing to truncate, so the data is written as read
        # from the camera (see `#write_to`), without holding all of it
        # in memory, into a temporary file next to the target one.
        created_dirs = missing_dirs(path.parent)
        Dir.mkdir_p(path.dirname)

        # NOTE: Unlike `File.tempfile` (creating it with `0o600` permissions),
        # it's created with the same permissions as the target one would be,
        # under a random name, which can't be guessed (nor clash) in practice.
        # It's not named after the target one, since that one might take up
        # (almost) all of the file name length supported by the filesystem.
        tempfile = path.parent / ".gphoto2-#{Random::Secure.hex(8)}.part"
        begin
          File.open(tempfile, "w") { |file| write_to(file) }
          # Renaming replaces the target file atomically, including the one
          # created meanwhile (i.e. by another writer), as with existing files
          File.rename(tempfile, path)
        rescue ex
          # Cleaning up is best-effort only, which must not mask the original
          # exception, i.e. when something else has been written there since
          begin
            File.delete?(tempfile)
            # Deepest first, raising (and so stopping) at the non-empty ones
            created_dirs.each { |dir| Dir.delete?(dir) }
          rescue File::Error
          end
          raise ex
        end
      end
    end

    # Returns the directories missing along the given *dir* path (itself
    # included), deepest first.
    private def missing_dirs(dir : Path) : Array(Path)
      dirs = [] of Path
      until Dir.exists?(dir) || dir.parent == dir
        dirs << dir
        dir = dir.parent
      end
      dirs
    end

    # Deletes file from the camera.
    #
    # Raises `GPhoto2::Error` for preview files, which aren't stored on the camera.
    def delete : Nil
      check_stored!
      _delete
    end

    # :nodoc:
    #
    # Sets file `#data` and `#size` at once.
    #
    # NOTE: Given data will be copied to a newly allocated memory.
    # NOTE: Used internally by the `CameraFolder#put` method.
    def data=(bytes : Bytes)
      # We need to allocate memory for the data outside of the GC
      # to avoid "pointer being freed was not allocated" error.
      #
      # It'll be freed by libgphoto2 in `gp_file_unref` / `gp_file_clean`,
      # through the `#finalize -> #close -> #free` call sequence.
      data = LibC.malloc(bytes.bytesize).as(UInt8*)

      # NOTE: `malloc(0)` might legitimately return a null pointer
      if data.null? && !bytes.empty?
        raise Error.from_code(LibGPhoto2::GP_ERROR_NO_MEMORY)
      end
      data.copy_from(bytes.to_unsafe, bytes.size)

      begin
        set_data_and_size(data, bytes.bytesize)
      rescue ex
        # libgphoto2 takes over the data only when it succeeds
        LibC.free(data)
        raise ex
      end
      # Previous data (if any) has been freed by libgphoto2,
      # and the new data shouldn't get overwritten by a download.
      @data_and_size = {data, LibC::ULong.new(bytes.bytesize)}
      bytes
    end

    # Returns pointer file data.
    def data : UInt8*
      data_and_size.first
    end

    # Returns file size (in bytes).
    def size : UInt64
      data_and_size.last.to_u64
    end

    # Returns a copy of file `#data` as `Bytes`.
    #
    # NOTE: The data is copied, since the original buffer is owned by
    # libgphoto2, and freed along with the file (see `#close`).
    # Use `#write_to` or `#save` to avoid the copy.
    #
    # NOTE: Raises `OverflowError` for files larger than `Int32::MAX` bytes,
    # which `Bytes` can't hold; use `#write_to` or `#save` for those instead.
    def to_slice : Bytes
      data.to_slice(size).dup
    end

    # Writes file `#data` to the given *io*, without copying it first.
    #
    # Writes (at most) *size* bytes of the file, starting at *offset*, when
    # given, or up to the end of the file otherwise, writing less when the
    # end of the file is reached (or nothing, when *offset* is past it).
    #
    # Unless the data is at hand already (i.e. of previews, or after
    # accessing `#data`), it's read from the camera in chunks, so that the
    # whole file is never held in memory (i.e. for large videos). Camera
    # drivers not supporting that at all, or past some offset (i.e. 4 GiB,
    # for some PTP cameras) get the whole file downloaded instead.
    #
    # ```
    # file = camera.preview
    # file.write_to(STDOUT)
    #
    # # Write the file, skipping its first 1 KiB
    # file.write_to(STDOUT, 1024)
    #
    # # Write (at most) 1 KiB of the file, starting at 512 bytes
    # file.write_to(STDOUT, 512, 1024)
    # ```
    #
    # Raises `ArgumentError` if *offset* or *size* is negative, or if
    # *offset* is larger than `UInt64::MAX` (the largest one libgphoto2
    # takes). Unlike with `#read(offset, size)`, *size* isn't limited
    # to `Int32::MAX`, since the data isn't held in memory as a whole.
    #
    # Returns the number of bytes written, which is less than *size* when
    # the end of the file is reached. Compare it with the size promised
    # upfront (i.e. in the `Content-Length` HTTP header, based on the size
    # reported by the camera, see `#info`), since that might be bogus.
    #
    # NOTE: When writing the ranges of the same file over and over (i.e.
    # serving HTTP `Range` requests), keep using the same `CameraFile`, since
    # camera drivers not supporting reading files in chunks get the whole
    # file downloaded for each one of them otherwise (kept until `#close`).
    # Reading from the camera is blocking, so the other fibers running on
    # the same thread don't get to run while each chunk is read. In
    # multithreaded environments, the camera must not be accessed from
    # multiple threads at once (i.e. guard it with a `Mutex`).
    def write_to(io : IO, offset : Int = 0, size : Int? = nil) : UInt64
      offset, size = check_range(offset, size)
      return 0_u64 if size.zero?

      if whole?
        write_data_to(io, offset, size)
      else
        stream_to(io, offset, size)
      end
    end

    # Reads file directly from the camera.
    #
    # NOTE: Preview files, and the files captured to the internal RAM of the
    # camera (see `Camera#capture`) aren't stored on the camera, so their
    # (already captured) data is returned instead, see `#to_slice`.
    def read : Bytes
      preview? || unstored? ? to_slice : _read
    end

    # Reads (at most) *size* bytes of the file directly from the camera,
    # starting at *offset*, without downloading the whole file.
    #
    # Returns less than *size* bytes when the end of the file is reached
    # (or none, when *offset* is past it).
    #
    # ```
    # # Read the first 2 bytes (i.e. the JPEG marker)
    # file.read(0, 2) # => Bytes[255, 216]
    # ```
    #
    # Raises `ArgumentError` if *offset* or *size* is negative, if *offset*
    # is larger than `UInt64::MAX` (the largest one libgphoto2 takes), or if
    # *size* is larger than `Int32::MAX`, which `Bytes` can't hold.
    #
    # NOTE: Camera drivers not supporting reading files in chunks (or past
    # some offset, see `#write_to`) get the whole file downloaded instead.
    # The data at hand already (i.e. of previews, or of the files captured
    # to the internal RAM of the camera, see `Camera#capture`) is used as
    # well, without reading it from the camera once again.
    def read(offset : Int, size : Int) : Bytes
      offset, count = check_range(offset, size)
      raise ArgumentError.new("Size too large: #{size}") if size > MAX_READ_SIZE
      return Bytes.empty if count.zero?

      if whole?
        slice_data(offset, count.to_i32)
      else
        read_range(offset, count.to_i32)
      end
    end

    # Checks the *offset* and *size* of a range of the file, returning both
    # of them, with the latter clamped, so that the range doesn't extend past
    # the largest offset (which is also what it is when *size* is `nil`,
    # meaning up to the end of the file).
    #
    # Raises `ArgumentError` if either one is negative, or if *offset* is
    # larger than `UInt64::MAX`, the largest one libgphoto2 takes.
    private def check_range(offset : Int, size : Int?) : {UInt64, UInt64}
      raise ArgumentError.new("Negative offset: #{offset}") if offset.negative?
      raise ArgumentError.new("Offset too large: #{offset}") if offset > UInt64::MAX
      raise ArgumentError.new("Negative size: #{size}") if size.try(&.negative?)

      offset = offset.to_u64
      # Files can't extend past the largest offset, which also keeps
      # the offsets of the chunks read from overflowing
      max_size = UInt64::MAX - offset
      {offset, size && size < max_size ? size.to_u64 : max_size}
    end

    # :nodoc:
    #
    # Returns the mime type of the file.
    def mime_type : String?
      CameraFile.known_mime_type(get_mime_type)
    end

    # :nodoc:
    #
    # Sets the mime type of the file.
    #
    # Raises `InvalidValueError` if *type* is longer than 63 bytes,
    # or contains a null byte.
    #
    # NOTE: Used internally by the `CameraFolder#put` method.
    def mime_type=(type : String?)
      set_mime_type(type || DEFAULT_MIME_TYPE)
      type
    end

    # :nodoc:
    #
    # Returns the modification time of the file.
    def mtime : Time?
      get_mtime
    end

    # :nodoc:
    #
    # Sets the modification time of the file.
    #
    # NOTE: Used internally by the `CameraFolder#put` method.
    def mtime=(time : Time?)
      set_mtime(time)
      time
    end

    # Returns an object containing information about the file.
    #
    # Raises `GPhoto2::Error` for preview files, which aren't stored on the camera.
    def info : CameraFileInfo
      check_stored!
      get_info
    end

    # Otherwise libgphoto2 fails with a cryptic "The path '.' is not absolute."
    private def check_stored! : Nil
      if preview?
        raise Error.new "Preview files aren't stored on the camera",
          LibGPhoto2::GP_ERROR_NOT_SUPPORTED
      end
    end

    private def new
      GPhoto2.check! \
        LibGPhoto2.gp_file_new(out ptr)
      self.ptr = ptr
    end

    # NOTE: libgphoto2 might hold its own references to the file
    # (i.e. the filesystem cache, after `CameraFolder#put`), so we
    # must only drop ours, instead of freeing it unconditionally.
    private def free
      GPhoto2.check! \
        LibGPhoto2.gp_file_unref(self)
      self.ptr = nil
      @data_and_size = nil
    end

    private getter data_and_size : {UInt8*, LibC::ULong} do
      if preview?
        # Previews carry data of their own, which can't be downloaded
        # again once freed, while the newly allocated file would be empty
        raise GPhoto2::Exception.new("Preview file has been closed") unless ptr?
      else
        get
      end
      get_data_and_size
    end

    # Whether the file data is to be used as a whole, rather than read from
    # the camera in chunks: when it's at hand already, or when the file isn't
    # stored on the camera, and so is available as a whole only.
    private def whole? : Bool
      !!@data_and_size || preview? || unstored?
    end

    private def get_data_and_size
      GPhoto2.check! \
        LibGPhoto2.gp_file_get_data_and_size(self, out data, out size)
      {data, size}
    end

    private def set_data_and_size(data, size)
      GPhoto2.check! \
        LibGPhoto2.gp_file_set_data_and_size(self, data, size)
    end

    private def get
      context.check! \
        LibGPhoto2.gp_camera_file_get(@camera, folder, name, Type::Normal, self, context)
    end

    # Writes (at most) *size* bytes of `#data` to *io*, starting at *offset*,
    # returning the number of bytes written.
    private def write_data_to(io : IO, offset : UInt64, size : UInt64) : UInt64
      # Written in chunks, since `Bytes` can't hold more than `Int32::MAX`
      # bytes, while files (i.e. videos) might be larger than that
      ptr, data_size = data, self.size
      return 0_u64 if offset >= data_size

      count = Math.min(size, data_size - offset)
      ptr, remaining = ptr + offset, count
      while remaining > 0
        chunk_size = Math.min(remaining, MAX_SLICE_SIZE.to_u64)
        io.write(ptr.to_slice(chunk_size))
        ptr += chunk_size
        remaining -= chunk_size
      end
      count
    end

    # Writes (at most) *size* bytes of the file to *io*, starting at
    # *offset*, as read from the camera chunk by chunk, returning the number
    # of bytes written.
    private def stream_to(io : IO, offset : UInt64, size : UInt64) : UInt64
      # Not larger than needed, i.e. when writing just a few bytes
      buffer = Bytes.new(Math.min(CHUNK_SIZE.to_u64, size).to_i32)
      count = 0_u64

      while count < size
        chunk_size = Math.min(buffer.size.to_u64, size - count).to_i32
        chunk_read = try_read_chunk(buffer[0, chunk_size], offset + count, first: count.zero?)

        unless chunk_read
          # Drivers might not support reading files in chunks at all, or
          # past some offset (i.e. 4 GiB, for some PTP cameras), in which
          # case the file is downloaded as a whole, and written from where
          # the reading left off
          return count + write_data_to(io, offset + count, size - count)
        end
        # See `#_read`
        break if chunk_read.zero?

        io.write(buffer[0, chunk_read])
        count += chunk_read
      end
      count
    end

    # Reads a chunk of the file starting at *offset* into *buffer*,
    # returning the number of bytes read, or `nil` if the camera driver
    # doesn't support reading the file in chunks (at that *offset*).
    #
    # NOTE: Reading the *first* chunk (of the file, or of a range of it, see
    # `#read`) might fail with other errors too, since libgphoto2 passes the
    # reads to the camera driver as-is, bypassing its filesystem cache.
    # That's the case for i.e. files captured to the internal RAM of PTP
    # cameras (stored under `/`, not on any of the storages), which are
    # available from the cache only. The file is then downloaded as a whole
    # instead, which fails on its own if it's not available at all.
    private def try_read_chunk(buffer : Bytes, offset : UInt64, *, first : Bool) : UInt64?
      size = buffer.size.to_u64
      rc = LibGPhoto2.gp_camera_file_read(@camera, folder, name, Type::Normal,
        offset, buffer, pointerof(size), context)

      tolerated = context.check?(rc) do |result|
        if first
          # Cancellation (see `Context#cancel_callback`) must not be retried
          !result.cancel?
        else
          # Reading worked before, so any other error is a genuine one
          result.not_supported?
        end
      end
      return unless tolerated

      # Drivers passing the reads to the camera as-is might report more data
      # than requested, which would otherwise end up past the end of *buffer*
      if size > buffer.size
        raise Error.new("Camera reported reading more data than requested",
          LibGPhoto2::GP_ERROR_CORRUPTED_DATA)
      end
      size
    end

    private def _read : Bytes
      # Knowing the file size upfront allows allocating a buffer of the
      # right size (+1 byte, so that the end of file is detected without
      # growing it), otherwise it grows as needed.
      capacity = expected_size.try do |size|
        # NOTE: Capped before adding 1, since the size might be bogus
        (Math.min(size, MAX_PREALLOCATED_SIZE.to_u64 - 1) + 1).to_i32
      end

      # Starts with (at most) a single chunk, since reading the file in chunks
      # might turn out not to be supported (see below), in which case a buffer
      # of the expected size would have been allocated for nothing
      buffer = Bytes.new(Math.min(capacity || BUFFER_SIZE, CHUNK_SIZE))
      offset = 0

      loop do
        if offset == buffer.size
          if buffer.size == MAX_READ_SIZE
            # The file might end right at the limit, which needs to be
            # checked before giving up
            # (see below for the lack of support)
            unless size = try_read_chunk(Bytes.new(1), offset.to_u64, first: false)
              return to_slice
            end
            break if size.zero?
            raise Error.from_code(LibGPhoto2::GP_ERROR_FIXED_LIMIT_EXCEEDED)
          end
          # Grow to the expected size right away, if known (and not reached
          # yet), otherwise geometrically, to keep the number of copies low
          new_size =
            if capacity && capacity > buffer.size
              capacity
            else
              Math.min(Math.max(buffer.size.to_i64 * 2, BUFFER_SIZE), MAX_READ_SIZE).to_i32
            end
          buffer = grow(buffer, new_size)
        end
        # Request chunks of (at most) a constant size from the camera
        chunk_size = Math.min(CHUNK_SIZE, buffer.size - offset)
        size = try_read_chunk(buffer[offset, chunk_size], offset.to_u64, first: offset.zero?)

        # Drivers might not support reading files in chunks (see `#stream_to`),
        # in which case the file is downloaded as a whole instead
        return to_slice unless size

        # Drivers might return less data than requested before reaching
        # the end of the file, which is signaled by an empty read instead.
        break if size.zero?
        offset += size
      end

      # i.e. when the expected size was larger than the actual one
      trim(buffer, offset)
    end

    # Reads (at most) *size* bytes starting at *offset*, see `#read`.
    private def read_range(offset : UInt64, size : Int32) : Bytes
      # Grown as needed, rather than allocated upfront, since the file might
      # be (much) smaller than *size* (i.e. when reading it up to its end)
      buffer = Bytes.new(Math.min(size, CHUNK_SIZE))
      count = 0

      while count < size
        if count == buffer.size
          buffer = grow(buffer, Math.min(buffer.size.to_i64 * 2, size.to_i64).to_i32)
        end
        # Request chunks of (at most) a constant size from the camera
        chunk_size = Math.min(CHUNK_SIZE, buffer.size - count)
        chunk_read = try_read_chunk(buffer[count, chunk_size], offset + count, first: count.zero?)

        # Drivers might not support reading files in chunks (see `#stream_to`),
        # in which case the file is downloaded as a whole instead
        return slice_data(offset, size) unless chunk_read

        # See `#_read`
        break if chunk_read.zero?
        count += chunk_read
      end

      trim(buffer, count)
    end

    # Returns a copy of *buffer*, grown to the given *size*.
    private def grow(buffer : Bytes, size : Int32) : Bytes
      Bytes.new(size).tap(&.copy_from(buffer))
    end

    # Returns the first *size* bytes of *buffer*, copied when that's less
    # than half of it, so that the (mostly) unused memory isn't held on to.
    private def trim(buffer : Bytes, size : Int32) : Bytes
      return Bytes.empty if size.zero?
      size < buffer.size // 2 ? buffer[0, size].dup : buffer[0, size]
    end

    # Returns a copy of (at most) *size* bytes of `#data`, starting at *offset*.
    private def slice_data(offset : UInt64, size : Int32) : Bytes
      data_size = self.size
      return Bytes.empty if offset >= data_size

      count = Math.min(size.to_u64, data_size - offset)
      (data + offset).to_slice(count.to_i32).dup
    end

    # Returns the size of the file as reported by the camera, if known.
    private def expected_size : UInt64?
      rc = LibGPhoto2.gp_camera_file_get_info(@camera, folder, name, out info, context)

      # Cancellation (see `Context#cancel_callback`) must not be mistaken
      # for the file info not being available
      return unless context.check?(rc) { |result| !result.cancel? }

      CameraFileInfo.new(info).file?.try(&.size)
    end

    # :nodoc:
    #
    # Returns the given mime *type*, or `nil` if it's empty or unknown
    # (see `UNKNOWN_MIME_TYPES`).
    protected def self.known_mime_type(type : String) : String?
      type unless type.empty? || type.in?(UNKNOWN_MIME_TYPES)
    end

    private def get_mime_type
      GPhoto2.check! \
        LibGPhoto2.gp_file_get_mime_type(self, out ptr)
      ptr ? String.new(ptr) : ""
    end

    private def set_mime_type(mime_type)
      # libgphoto2 copies the mime type into a fixed-size buffer
      # (with `strncpy`), leaving it unterminated if it doesn't fit.
      if mime_type.bytesize >= MAX_MIME_TYPE_SIZE
        raise InvalidValueError.new \
          "Mime type too long (max #{MAX_MIME_TYPE_SIZE - 1} bytes): #{mime_type.inspect}"
      end
      if mime_type.includes?('\0')
        raise InvalidValueError.new("Invalid mime type: #{mime_type.inspect}")
      end
      GPhoto2.check! \
        LibGPhoto2.gp_file_set_mime_type(self, mime_type)
    end

    private def get_mtime
      GPhoto2.check! \
        LibGPhoto2.gp_file_get_mtime(self, out mtime)
      GPhoto2.time_from(mtime) unless mtime == 0
    end

    private def set_mtime(mtime)
      GPhoto2.check! \
        LibGPhoto2.gp_file_set_mtime(self, mtime.try(&.to_unix) || 0)
    end

    private def get_info
      context.check! \
        LibGPhoto2.gp_camera_file_get_info(@camera, folder, name, out info, context)
      CameraFileInfo.new info
    end

    private def _delete
      context.check! \
        LibGPhoto2.gp_camera_file_delete(@camera, folder, name, context)
    end
  end
end
