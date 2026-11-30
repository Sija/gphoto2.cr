module GPhoto2
  class CameraFile
    # Returns the media type of the file, or `nil` if it can't be told.
    #
    # Consults, in order (and only as far as needed):
    #
    # - the mime type of the file data, once it's at hand (i.e. downloaded,
    #   or a preview), as set by the camera driver
    # - the mime type reported by the camera in the file `#info`, for files
    #   stored on the camera, without downloading them
    # - the leading bytes of the data, for the previews of unknown mime type
    #   (named `PREVIEW_FILENAME`, which tells nothing), instead of the next one
    # - the file name extension of the file formats used by the cameras,
    #   i.e. `image/x-canon-cr2` for `IMG_0001.CR2`
    #
    # The first one known wins, unless it's too generic (i.e. `image/x-raw`)
    # while any of the next ones is more specific. The mime types are lowercased
    # and stripped of the parameters (i.e. `; charset=utf-8`), and the unknown
    # (i.e. `application/octet-stream`) or malformed ones are skipped.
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
    # NOTE: Other file formats aren't told by the extension, which is left
    # to the `MIME` database, as a fallback:
    #
    # ```
    # require "mime"
    #
    # file.content_type || MIME.from_filename?(file.name)
    # ```
    def content_type : String?
      weak_type = nil
      each_content_type do |type|
        return type unless type.in?(MimeType::WEAK)
        weak_type ||= type
      end
      weak_type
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
      MimeType.from_filename?(path).try { |type| yield type }
    end

    # Data of closed previews is gone, and can't be downloaded again.
    private def data_content_type : String?
      return unless ptr?

      data, size = data_and_size
      return if data.null? || size.zero?

      # Enough for any of the magic numbers
      MimeType.from_data?(Bytes.new(data, Math.min(size, 16).to_i, read_only: true))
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
