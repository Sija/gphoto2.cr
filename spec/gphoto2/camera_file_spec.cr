require "../spec_helper"

module GPhoto2
  describe CameraFile do
    it "allocates memory lazily" do
      with_directory_camera do |camera|
        files = (camera / "DCIM").files
        files.first.ptr?.should be_nil
        files.first.size.should eq 5
        files.first.ptr?.should be_truthy
      end
    end

    it "makes relative paths absolute and normalizes them" do
      with_directory_camera do |camera|
        file = CameraFile.new(camera, "DCIM/sub/../a.jpg")
        file.path.should eq Path.posix("/DCIM/a.jpg")
        file.should eq camera.blob("/DCIM/a.jpg")
        file.size.should eq 5
      end
    end

    it "rejects paths pointing to a folder" do
      with_directory_camera do |camera|
        ["", "/", "DCIM/..", Path.posix("/"), "/DCIM/", "DCIM/.", "/DCIM/sub/..", Path.windows("DCIM\\.."), Path.windows("DCIM\\")].each do |path|
          expect_raises(ArgumentError, "Invalid file path") do
            CameraFile.new(camera, path)
          end
        end
        expect_raises(ArgumentError, "Invalid file path") do
          camera.blob("/")
        end
      end
    end

    it "is a preview only when created without a path" do
      with_directory_camera do |camera|
        CameraFile.new(camera).preview?.should be_true
        CameraFile.new(camera, CameraFile::PREVIEW_FILENAME).preview?.should be_false
      end
    end

    it "exposes path parts" do
      with_directory_camera do |camera|
        file = camera.blob("/DCIM/sub/b.jpg")
        file.name.should eq "b.jpg"
        file.folder.should eq "/DCIM/sub"
        file.preview?.should be_false
      end
    end

    it "returns file data" do
      with_directory_camera do |camera|
        file = camera.blob("/DCIM/a.jpg")
        file.size.should eq 5
        String.new(file.to_slice).should eq "hello"
      end
    end

    it "returns file info" do
      with_directory_camera do |camera|
        info = camera.blob("/DCIM/a.jpg").info.file
        info.size.should eq 5
        info.mtime.should be_a Time
      end
    end

    describe "#info" do
      it "raises for preview files" do
        with_fake_camera do |camera|
          expect_raises(GPhoto2::Error, "Preview files aren't stored on the camera") do
            camera.preview.info
          end
        end
      end
    end

    describe "#read" do
      it "raises when the camera reports reading more data than requested" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, over_read: 1)
          file = camera.blob("/DCIM/a.jpg")
          expect_raises(GPhoto2::Error, "Camera reported reading more data than requested") do
            file.read
          end
          expect_raises(GPhoto2::Error, "Camera reported reading more data than requested") do
            file.write_to(IO::Memory.new)
          end
        end
      end

      it "reads the files stored under the root folder in chunks" do
        with_directory_camera do |camera|
          # i.e. the root of the memory card, for CHDK cameras
          stub = stub_file_read(camera, "on the card".to_slice)
          camera.blob("/a.jpg").read.should eq "on the card".to_slice

          io = IO::Memory.new
          camera.blob("/a.jpg").write_to(io)
          io.to_s.should eq "on the card"

          stub.reads.should be > 0
          stub.downloads.should eq 0
        end
      end

      it "returns the data of preview files" do
        with_fake_camera do |camera|
          FakeDriver.preview_data = "preview data"
          camera.preview.read.should eq "preview data".to_slice
        end
      end

      [0, 5, CameraFile::BUFFER_SIZE, CameraFile::BUFFER_SIZE * 2, CameraFile::BUFFER_SIZE * 2 + 123, CameraFile::CHUNK_SIZE, CameraFile::CHUNK_SIZE * 2 + 123].each do |size|
        it "reads #{size} bytes in chunks" do
          with_directory_camera do |camera|
            data = Bytes.new(size) { |i| (i % 251).to_u8 }
            stub_file_read(camera, data)
            camera.blob("/DCIM/a.jpg").read.should eq data
          end
        end

        it "reads #{size} bytes with a matching reported size" do
          with_directory_camera do |camera|
            data = Bytes.new(size) { |i| (i % 251).to_u8 }
            stub_file_read(camera, data, reported_size: size.to_u64)
            camera.blob("/DCIM/a.jpg").read.should eq data
          end
        end
      end

      it "downloads the file when reading it in chunks is not supported" do
        with_directory_camera do |camera|
          # The "Directory Browse" driver doesn't support partial reads at all
          camera.blob("/DCIM/a.jpg").read.should eq "hello".to_slice
        end
      end

      it "downloads the file when reading it in chunks stops being supported" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: CameraFile::CHUNK_SIZE.to_u64)
          camera.blob("/DCIM/a.jpg").read.should eq data
          stub.downloads.should eq 1
        end
      end

      it "downloads the file when reading it in chunks fails right away" do
        with_directory_camera do |camera|
          # i.e. PTP cameras, for the files captured to their internal RAM
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR)
          camera.blob("/DCIM/a.jpg").read.should eq data
          stub.downloads.should eq 1
        end
      end

      it "does not allocate memory upfront when reading in chunks is not supported" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 50_000_000_u64, unsupported_from: 0_u64)
          # NOTE: See "does not allocate memory upfront for bogus reported sizes"
          total_bytes = GC.stats.total_bytes
          camera.blob("/DCIM/a.jpg").read.should eq "hello".to_slice
          (GC.stats.total_bytes - total_bytes).should be <= CameraFile::CHUNK_SIZE + 1024 * 1024
        end
      end

      it "reads files larger than a chunk with a matching reported size" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 3 + 123) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, reported_size: data.size.to_u64, max_read_size: 100_000_u64)
          bytes = camera.blob("/DCIM/a.jpg").read
          bytes.should eq data
          LibGC.size(bytes.to_unsafe).should be < data.size + 64 * 1024
        end
      end

      it "keeps reading after short reads" do
        with_directory_camera do |camera|
          data = Bytes.new(3000) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, max_read_size: 1000_u64)
          camera.blob("/DCIM/a.jpg").read.should eq data
        end
      end

      it "keeps reading after short reads with a matching reported size" do
        with_directory_camera do |camera|
          data = Bytes.new(3000) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, reported_size: data.size.to_u64, max_read_size: 1000_u64)
          camera.blob("/DCIM/a.jpg").read.should eq data
        end
      end

      it "grows the buffer to the reported size past the first chunk" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 3 // 2) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, reported_size: data.size.to_u64)
          bytes = camera.blob("/DCIM/a.jpg").read
          bytes.should eq data
          LibGC.size(bytes.to_unsafe).should be < data.size + 64 * 1024
        end
      end

      it "reads files larger than their reported size" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::BUFFER_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, reported_size: 10_u64)
          camera.blob("/DCIM/a.jpg").read.should eq data
        end
      end

      it "allocates only as much memory as needed for the reported size" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::BUFFER_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data, reported_size: data.size.to_u64)
          bytes = camera.blob("/DCIM/a.jpg").read
          bytes.should eq data
          LibGC.size(bytes.to_unsafe).should be < data.size + 64 * 1024
        end
      end

      it "does not allocate memory upfront for bogus reported sizes" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 0xFFFFFFFF_u64)
          # NOTE: Bytes allocated are counted, since the heap size grows
          # (in proportion to its current size) at the discretion of the GC
          total_bytes = GC.stats.total_bytes
          camera.blob("/DCIM/a.jpg").read.should eq "hello".to_slice
          (GC.stats.total_bytes - total_bytes).should be <= CameraFile::MAX_PREALLOCATED_SIZE + 1024 * 1024
        end
      end

      it "does not ignore cancellation while looking up the file size" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 5_u64)
          # Cancel only the first operation, which is the file info lookup
          checks = 0
          camera.context.cancel_callback = -> { (checks += 1) == 1 }

          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").read
          end
          error.code.should eq LibGPhoto2::GP_ERROR_CANCEL
        end
      end

      it "does not ignore callback exceptions while looking up the file size" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 5_u64)
          # Raise only within the first operation, which is the file info lookup
          checks = 0
          camera.context.cancel_callback = -> {
            if (checks += 1) == 1
              raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_IO)
            end
            false
          }

          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").read
          end
          error.code.should eq LibGPhoto2::GP_ERROR_IO
        end
      end

      it "does not overflow on the maximum reported size" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: UInt64::MAX)
          camera.blob("/DCIM/a.jpg").read.should eq "hello".to_slice
        end
      end

      it "does not hold on to unused memory when the reported size is too large" do
        with_directory_camera do |camera|
          data = "hello".to_slice
          stub_file_read(camera, data, reported_size: 10_000_000_u64)
          bytes = camera.blob("/DCIM/a.jpg").read
          bytes.should eq data
          LibGC.size(bytes.to_unsafe).should be < 1024
        end
      end
    end

    describe "#read(offset, size)" do
      data = Bytes.new(CameraFile::CHUNK_SIZE * 3 + 123) { |i| (i % 251).to_u8 }

      [{0, 10}, {5, 10}, {CameraFile::CHUNK_SIZE - 5, 10}, {123, CameraFile::CHUNK_SIZE * 2 + 7}].each do |(offset, size)|
        it "reads #{size} bytes at #{offset} in chunks, without downloading the file" do
          with_directory_camera do |camera|
            stub = stub_file_read(camera, data)
            camera.blob("/DCIM/a.jpg").read(offset, size).should eq data[offset, size]
            stub.downloads.should eq 0
          end
        end
      end

      it "reads the range despite the camera returning less data than requested" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, max_read_size: 1000_u64)
          camera.blob("/DCIM/a.jpg").read(500, 2500).should eq data[500, 2500]
          stub.reads.should eq 3
        end
      end

      it "returns less data when reaching the end of the file" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          file.read(3, 10).should eq "lo".to_slice
          file.read(5, 10).should be_empty
          file.read(100, 10).should be_empty
        end
      end

      it "returns no data for zero size, without reading the file" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          camera.blob("/DCIM/a.jpg").read(1, 0).should be_empty
          stub.reads.should eq 0
          stub.downloads.should eq 0
        end
      end

      it "downloads the file when reading in chunks is not supported" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, unsupported_from: 0_u64)
          camera.blob("/DCIM/a.jpg").read(5, 10).should eq data[5, 10]
          stub.downloads.should eq 1
        end
      end

      it "downloads the file when reading in chunks is not supported past some offset" do
        with_directory_camera do |camera|
          limit = CameraFile::CHUNK_SIZE.to_u64
          # Returning the first 5 bytes only, so that the rest is read past the limit
          stub = stub_file_read(camera, data, unsupported_from: limit, max_read_size: 5_u64)
          camera.blob("/DCIM/a.jpg").read(limit - 5, 10).should eq data[limit - 5, 10]
          stub.downloads.should eq 1
        end
      end

      it "downloads the file when reading the range fails right away" do
        with_directory_camera do |camera|
          # i.e. PTP cameras, for the files captured to their internal RAM
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR)
          camera.blob("/DCIM/a.jpg").read(5, 10).should eq data[5, 10]
          stub.downloads.should eq 1
        end
      end

      it "raises when reading the rest of the range fails" do
        with_directory_camera do |camera|
          stub_file_read(camera, data, unsupported_from: CameraFile::CHUNK_SIZE.to_u64, error: LibGPhoto2::GP_ERROR_IO)
          expect_raises(GPhoto2::Error, "Reading failed") do
            camera.blob("/DCIM/a.jpg").read(0, CameraFile::CHUNK_SIZE + 10)
          end
        end
      end

      it "raises when the camera reports reading more data than requested" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, over_read: 1)
          expect_raises(GPhoto2::Error, "Camera reported reading more data than requested") do
            camera.blob("/DCIM/a.jpg").read(1, 2)
          end
        end
      end

      it "does not download the file when reading the range is cancelled" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR_CANCEL)
          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").read(5, 10)
          end
          error.code.should eq LibGPhoto2::GP_ERROR_CANCEL
          stub.downloads.should eq 0
        end
      end

      it "does not mistake callback exceptions for the lack of support" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, unsupported_from: 0_u64)
          camera.context.idle_callback = -> : Nil {
            raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_NOT_SUPPORTED)
          }
          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").read(5, 10)
          end
          stub.downloads.should eq 0
        end
      end

      it "reads the range from the camera once again after closing the file" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          file.data
          file.close
          file.read(1, 3).should eq "ell".to_slice
          stub.reads.should eq 1
          stub.downloads.should eq 1
        end
      end

      it "raises for closed preview files" do
        with_fake_camera do |camera|
          file = camera.preview
          file.close
          expect_raises(GPhoto2::Exception, "Preview file has been closed") do
            file.read(0, 1)
          end
        end
      end

      it "uses the data at hand already" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          file.data
          file.read(1, 3).should eq "ell".to_slice
          file.read(4, 10).should eq "o".to_slice
          file.read(10, 1).should be_empty
          stub.reads.should eq 0
          stub.downloads.should eq 1
        end
      end

      it "returns the data of preview files" do
        with_fake_camera do |camera|
          FakeDriver.preview_data = "preview data"
          camera.preview.read(8, 100).should eq "data".to_slice
        end
      end

      it "raises on negative offset or size" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          expect_raises(ArgumentError, "Negative offset: -1") { file.read(-1, 1) }
          expect_raises(ArgumentError, "Negative size: -1") { file.read(0, -1) }
        end
      end

      it "raises on offset too large for libgphoto2" do
        with_directory_camera do |camera|
          expect_raises(ArgumentError, "Offset too large") do
            camera.blob("/DCIM/a.jpg").read(UInt64::MAX.to_u128 + 1, 1)
          end
        end
      end

      it "returns no data at the largest offset, without reading the file" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          camera.blob("/DCIM/a.jpg").read(UInt64::MAX, 10).should be_empty
          stub.reads.should eq 0
        end
      end

      it "raises on size too large for Bytes" do
        with_directory_camera do |camera|
          expect_raises(ArgumentError, "Size too large") do
            camera.blob("/DCIM/a.jpg").read(0, Int32::MAX.to_i64 + 1)
          end
        end
      end
    end

    describe "#to_slice" do
      it "returns a copy of the data, valid after the file is closed" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          bytes = file.to_slice
          bytes.to_unsafe.should_not eq file.data
          file.close
          String.new(bytes).should eq "hello"
        end
      end
    end

    describe "#write_to" do
      it "writes file data to the given IO" do
        with_directory_camera do |camera|
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_s.should eq "hello"
        end
      end

      it "reads the file in chunks, without downloading it as a whole" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, max_read_size: 1000_u64)

          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_slice.should eq data
          stub.downloads.should eq 0
        end
      end

      it "reads the file in chunks of the given size" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data)

          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_slice.should eq data
          # Including the empty read, signaling the end of file
          stub.reads.should eq 4
        end
      end

      it "downloads the file when reading it in chunks is not supported" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: 0_u64)

          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_slice.should eq data
          stub.downloads.should eq 1
        end
      end

      it "downloads the rest of the file when reading it in chunks stops being supported" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: CameraFile::CHUNK_SIZE.to_u64)

          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_slice.should eq data
          stub.downloads.should eq 1
        end
      end

      it "downloads the file when reading it in chunks fails right away" do
        with_directory_camera do |camera|
          # i.e. PTP cameras, for the files captured to their internal RAM
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR)

          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io)
          io.to_slice.should eq data
          stub.downloads.should eq 1
        end
      end

      it "raises when reading the file in chunks fails midway" do
        with_directory_camera do |camera|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data, unsupported_from: CameraFile::CHUNK_SIZE.to_u64, error: LibGPhoto2::GP_ERROR_IO)

          io = IO::Memory.new
          expect_raises(GPhoto2::Error, "Reading failed") do
            camera.blob("/DCIM/a.jpg").write_to(io)
          end
          stub.downloads.should eq 0
        end
      end

      it "does not download the file when reading it is cancelled" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR_CANCEL)

          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").write_to(IO::Memory.new)
          end
          stub.downloads.should eq 0
        end
      end

      it "does not mistake callback exceptions for the lack of support" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, unsupported_from: 0_u64)
          camera.context.idle_callback = -> : Nil {
            raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_NOT_SUPPORTED)
          }

          io = IO::Memory.new
          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").write_to(io)
          end
          io.size.should eq 0
          stub.downloads.should eq 0
        end
      end
    end

    describe "#write_to(io, offset, size)" do
      data = Bytes.new(CameraFile::CHUNK_SIZE * 3 + 123) { |i| (i % 251).to_u8 }

      [{0, 10}, {5, 10}, {CameraFile::CHUNK_SIZE - 5, 10}, {123, CameraFile::CHUNK_SIZE * 2 + 7}].each do |(offset, size)|
        it "writes #{size} bytes at #{offset} in chunks, without downloading the file" do
          with_directory_camera do |camera|
            stub = stub_file_read(camera, data)
            io = IO::Memory.new
            camera.blob("/DCIM/a.jpg").write_to(io, offset, size)
            io.to_slice.should eq data[offset, size]
            stub.downloads.should eq 0
          end
        end
      end

      it "returns the number of bytes written" do
        with_directory_camera do |camera|
          stub_file_read(camera, data)
          file = camera.blob("/DCIM/a.jpg")
          file.write_to(IO::Memory.new).should eq data.size
          file.write_to(IO::Memory.new, 123, CameraFile::CHUNK_SIZE * 2 + 7).should eq CameraFile::CHUNK_SIZE * 2 + 7
          # Less than requested, when reaching the end of the file
          file.write_to(IO::Memory.new, data.size - 10, 100).should eq 10
          file.write_to(IO::Memory.new, data.size + 10).should eq 0
          file.write_to(IO::Memory.new, 1, 0).should eq 0
        end
      end

      it "returns the number of bytes written from the data at hand" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          file.data
          file.write_to(IO::Memory.new).should eq 5
          file.write_to(IO::Memory.new, 3, 10).should eq 2
          file.write_to(IO::Memory.new, 10).should eq 0
        end
      end

      it "returns the number of bytes written when the file is downloaded instead" do
        with_directory_camera do |camera|
          stub_file_read(camera, data, unsupported_from: 0_u64)
          camera.blob("/DCIM/a.jpg").write_to(IO::Memory.new, 5, 10).should eq 10
        end
      end

      it "counts both the bytes read in chunks and the ones written from the downloaded file" do
        with_directory_camera do |camera|
          limit = CameraFile::CHUNK_SIZE.to_u64
          stub = stub_file_read(camera, data, unsupported_from: limit)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, limit - 5).should eq data.size - (limit - 5)
          io.to_slice.should eq data[(limit - 5)..]
          stub.downloads.should eq 1
        end
      end

      it "writes up to the end of the file without size given" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, CameraFile::CHUNK_SIZE + 1)
          io.to_slice.should eq data[(CameraFile::CHUNK_SIZE + 1)..]
          stub.downloads.should eq 0
        end
      end

      it "takes sizes larger than Bytes can hold" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, 1, UInt64::MAX)
          io.to_s.should eq "ello"
        end
      end

      it "writes the range despite the camera returning less data than requested" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, max_read_size: 1000_u64)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, 500, 2500)
          io.to_slice.should eq data[500, 2500]
          stub.reads.should eq 3
        end
      end

      it "writes less data when reaching the end of the file" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          {3 => "lo", 5 => "", 100 => ""}.each do |offset, expected|
            io = IO::Memory.new
            file.write_to(io, offset, 10)
            io.to_s.should eq expected
          end
        end
      end

      it "writes no data for zero size, without reading the file" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, 1, 0)
          io.size.should eq 0
          stub.reads.should eq 0
          stub.downloads.should eq 0
        end
      end

      it "downloads the file when reading in chunks is not supported" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, unsupported_from: 0_u64)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, 5, 10)
          io.to_slice.should eq data[5, 10]
          stub.downloads.should eq 1
        end
      end

      it "writes the rest of the range from the downloaded file when reading in chunks is not supported past some offset" do
        with_directory_camera do |camera|
          limit = CameraFile::CHUNK_SIZE.to_u64
          # Returning the first 5 bytes only, so that the rest is read past the limit
          stub = stub_file_read(camera, data, unsupported_from: limit, max_read_size: 5_u64)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, limit - 5, 10)
          io.to_slice.should eq data[limit - 5, 10]
          stub.downloads.should eq 1
        end
      end

      it "downloads the file when reading the range fails right away" do
        with_directory_camera do |camera|
          # i.e. PTP cameras, for the files captured to their internal RAM
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, 5, 10)
          io.to_slice.should eq data[5, 10]
          stub.downloads.should eq 1
        end
      end

      it "raises when reading the rest of the range fails" do
        with_directory_camera do |camera|
          stub_file_read(camera, data, unsupported_from: CameraFile::CHUNK_SIZE.to_u64, error: LibGPhoto2::GP_ERROR_IO)
          expect_raises(GPhoto2::Error, "Reading failed") do
            camera.blob("/DCIM/a.jpg").write_to(IO::Memory.new, 5, CameraFile::CHUNK_SIZE + 10)
          end
        end
      end

      it "does not download the file when writing the range is cancelled" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, data, unsupported_from: 0_u64, error: LibGPhoto2::GP_ERROR_CANCEL)
          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").write_to(IO::Memory.new, 5, 10)
          end
          error.code.should eq LibGPhoto2::GP_ERROR_CANCEL
          stub.downloads.should eq 0
        end
      end

      it "uses the data at hand already" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          file = camera.blob("/DCIM/a.jpg")
          file.data
          io = IO::Memory.new
          file.write_to(io, 1, 3)
          file.write_to(io, 4)
          file.write_to(io, 10, 1)
          io.to_s.should eq "ello"
          stub.reads.should eq 0
          stub.downloads.should eq 1
        end
      end

      it "writes the data of preview files" do
        with_fake_camera do |camera|
          FakeDriver.preview_data = "preview data"
          io = IO::Memory.new
          camera.preview.write_to(io, 8)
          io.to_s.should eq "data"
        end
      end

      it "raises on negative offset or size" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          expect_raises(ArgumentError, "Negative offset: -1") { file.write_to(IO::Memory.new, -1) }
          expect_raises(ArgumentError, "Negative size: -1") { file.write_to(IO::Memory.new, 0, -1) }
        end
      end

      it "raises on offset too large for libgphoto2" do
        with_directory_camera do |camera|
          expect_raises(ArgumentError, "Offset too large") do
            camera.blob("/DCIM/a.jpg").write_to(IO::Memory.new, UInt64::MAX.to_u128 + 1)
          end
        end
      end

      it "writes no data at the largest offset, without reading the file" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice)
          io = IO::Memory.new
          camera.blob("/DCIM/a.jpg").write_to(io, UInt64::MAX)
          io.size.should eq 0
          stub.reads.should eq 0
        end
      end
    end

    describe "#save" do
      it "saves file data under its name by default" do
        with_directory_camera do |camera, dir|
          Dir.cd(File.join(dir, "DCIM", "sub")) do
            camera.blob("/DCIM/a.jpg").save
          end
          File.read(File.join(dir, "DCIM", "sub", "a.jpg")).should eq "hello"
        end
      end

      it "names preview files after the preview filename" do
        with_directory_camera do |camera|
          file = CameraFile.new(camera)
          file.preview?.should be_true
          file.name.should eq CameraFile::PREVIEW_FILENAME
        end
      end

      it "keeps the existing file when the download fails" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "out", "copy.jpg")
          Dir.mkdir_p(File.dirname(target))
          File.write(target, "previous")

          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/missing.jpg").save(target)
          end
          File.read(target).should eq "previous"
        end
      end

      it "does not leave a new file behind when the download fails" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "copy.jpg")
          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/missing.jpg").save(target)
          end
          File.exists?(target).should be_false
        end
      end

      it "keeps a broken symlink when the download fails" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "link.jpg")
          File.symlink(File.join(dir, "nowhere.jpg"), target)
          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/missing.jpg").save(target)
          end
          File.symlink?(target).should be_true
        end
      end

      it "raises the original error when the directories can't be removed" do
        with_directory_camera do |camera, dir|
          stub_file_read(camera, "hello".to_slice)
          target = File.join(dir, "new", "copy.jpg")
          other = File.join(dir, "new", "other.jpg")
          # Something else gets written to the created directory meanwhile
          camera.context.idle_callback = -> : Nil {
            File.write(other, "other")
            raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_IO)
          }

          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").save(target)
          end
          error.code.should eq LibGPhoto2::GP_ERROR_IO
          File.exists?(target).should be_false
          File.read(other).should eq "other"
        end
      end

      it "keeps a file created meanwhile when the download fails" do
        with_directory_camera do |camera, dir|
          stub_file_read(camera, "hello".to_slice)
          target = File.join(dir, "copy.jpg")
          # Another writer creates the target file during the transfer
          camera.context.idle_callback = -> : Nil {
            File.write(target, "other")
            raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_IO)
          }

          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").save(target)
          end
          File.read(target).should eq "other"
          Dir.children(dir).should_not contain(".copy.jpg")
          Dir.children(dir).select(&.ends_with?(".part")).should be_empty
        end
      end

      it "doesn't expose a partially written new file" do
        with_directory_camera do |camera, dir|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub_file_read(camera, data)
          target = File.join(dir, "copy.jpg")
          exposed = false
          camera.context.idle_callback = -> : Nil {
            exposed ||= File.exists?(target)
            nil
          }

          camera.blob("/DCIM/a.jpg").save(target)
          exposed.should be_false
          File.open(target, &.getb_to_end).should eq data
          Dir.children(dir).select(&.ends_with?(".part")).should be_empty
        end
      end

      it "saves a new file with the default permissions" do
        with_directory_camera do |camera, dir|
          stub_file_read(camera, "hello".to_slice)
          target = File.join(dir, "copy.jpg")
          reference = File.join(dir, "reference.jpg")
          File.write(reference, "")

          camera.blob("/DCIM/a.jpg").save(target)
          File.info(target).permissions.should eq File.info(reference).permissions
        end
      end

      it "saves a new file with a name as long as supported" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "#{"x" * 251}.jpg")
          camera.blob("/DCIM/a.jpg").save(target)
          File.read(target).should eq "hello"
        end
      end

      it "saves a new file without downloading it as a whole" do
        with_directory_camera do |camera, dir|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data)
          target = File.join(dir, "new", "copy.jpg")

          camera.blob("/DCIM/a.jpg").save(target)
          File.open(target, &.getb_to_end).should eq data
          stub.downloads.should eq 0
        end
      end

      it "downloads the file as a whole before overwriting an existing one" do
        with_directory_camera do |camera, dir|
          data = Bytes.new(CameraFile::CHUNK_SIZE * 2 + 123) { |i| (i % 251).to_u8 }
          stub = stub_file_read(camera, data)
          target = File.join(dir, "copy.jpg")
          File.write(target, "previous")

          camera.blob("/DCIM/a.jpg").save(target)
          File.open(target, &.getb_to_end).should eq data
          stub.downloads.should eq 1
        end
      end

      it "does not create directories when the download fails" do
        with_directory_camera do |camera, dir|
          expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/missing.jpg").save(File.join(dir, "new", "copy.jpg"))
          end
          Dir.exists?(File.join(dir, "new")).should be_false
        end
      end

      it "saves file data to the given path" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "out", "copy.jpg")
          camera.blob("/DCIM/a.jpg").save(target)
          File.read(target).should eq "hello"
        end
      end

      it "saves file data under its name inside the given directory" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "DCIM", "sub")
          camera.blob("/DCIM/a.jpg").save(target)
          File.read(File.join(target, "a.jpg")).should eq "hello"
        end
      end

      it "saves file data under its name inside a new directory given with a trailing separator" do
        with_directory_camera do |camera, dir|
          target = File.join(dir, "out", "new")
          camera.blob("/DCIM/a.jpg").save(target + File::SEPARATOR)
          File.read(File.join(target, "a.jpg")).should eq "hello"
        end
      end
    end

    describe "#delete" do
      it "raises for preview files" do
        with_fake_camera do |camera|
          expect_raises(GPhoto2::Error, "Preview files aren't stored on the camera") do
            camera.preview.delete
          end
        end
      end

      it "deletes the file from the camera" do
        with_directory_camera do |camera, dir|
          camera.blob("/DCIM/a.jpg").delete
          File.exists?(File.join(dir, "DCIM", "a.jpg")).should be_false
        end
      end
    end

    describe "#mtime" do
      it "returns nil for timestamps out of range" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          GPhoto2.check! LibGPhoto2.gp_file_set_mtime(file, Int64::MAX)
          file.mtime.should be_nil
        end
      end
    end

    describe "#mtime=" do
      it "sets the modification time" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          time = Time.unix(1_000_000)
          file.mtime = time
          file.mtime.should eq time
        end
      end
    end

    describe "#mime_type=" do
      it "sets the mime type" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.mime_type = "image/jpeg"
          file.mime_type.should eq "image/jpeg"
          file.mime_type = nil
          file.mime_type.should be_nil
        end
      end

      it "accepts mime types up to 63 bytes" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          type = "image/#{"x" * 57}"
          file.mime_type = type
          file.mime_type.should eq type
        end
      end

      it "rejects mime types longer than 63 bytes" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          expect_raises(ArgumentError, "Mime type too long") do
            file.mime_type = "image/#{"x" * 58}"
          end
        end
      end

      it "resets the mime type to the libgphoto2 default when given nil" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.mime_type = nil
          LibGPhoto2.gp_file_get_mime_type(file, out ptr)
          String.new(ptr).should eq CameraFile::DEFAULT_MIME_TYPE
        end
      end
    end

    describe "#mime_type" do
      it "returns nil for the unknown mime types" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          CameraFile::UNKNOWN_MIME_TYPES.each do |type|
            file.mime_type = type
            file.mime_type.should be_nil
          end
        end
      end

      it "normalizes the mime type" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.mime_type = " Image/JPEG; q=1 "
          file.mime_type.should eq "image/jpeg"
        end
      end

      it "returns nil for the malformed mime types" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          ["vnd.ms-excel", "image/", "/jpeg", "image/jp eg"].each do |type|
            file.mime_type = type
            file.mime_type.should be_nil
          end
        end
      end
    end

    describe "#content_type" do
      it "returns the mime type reported by the camera without downloading" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, reported_size: 5_u64)
          # Reported without the type, so it's told by the extension
          camera.blob("/DCIM/a.jpg").content_type.should eq "image/jpeg"
          stub.downloads.should eq 0
          stub.reads.should eq 0
        end
      end

      it "returns the mime type reported in the file info" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, reported_size: 5_u64, reported_type: "image/png")
          camera.blob("/DCIM/a.jpg").content_type.should eq "image/png"
          stub.downloads.should eq 0
        end
      end

      it "prefers a more specific extension over the weak mime type in the file info" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 5_u64, reported_type: LibGPhoto2::GP_MIME_RAW)
          camera.blob("/DCIM/a.jpg").content_type.should eq "image/jpeg"
        end
      end

      it "returns the mime type of the downloaded data" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/x.zzz")
          file.data = "data".to_slice
          file.mime_type = "image/png"
          file.content_type.should eq "image/png"
        end
      end

      it "prefers the mime type of the data over the one in the file info" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.data = "data".to_slice
          file.mime_type = "image/png"
          file.content_type.should eq "image/png"
        end
      end

      it "ignores the mime type set before downloading" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.mime_type = "image/png"
          file.content_type.should eq "image/jpeg"
        end
      end

      it "falls back to the extension when the file info is not available" do
        with_directory_camera do |camera|
          camera.blob("/DCIM/missing.CR2").content_type.should eq LibGPhoto2::GP_MIME_CR2
          camera.blob("/DCIM/missing.mp4").content_type.should eq "video/mp4"
        end
      end

      it "returns nil when it can't be told" do
        with_directory_camera do |camera|
          camera.blob("/DCIM/missing.zzz").content_type.should be_nil
          camera.blob("/DCIM/missing").content_type.should be_nil
        end
      end

      it "skips the unknown and malformed mime types" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/x.zzz")
          file.data = "data".to_slice
          [LibGPhoto2::GP_MIME_UNKNOWN, "vnd.ms-excel"].each do |type|
            file.mime_type = type
            file.content_type.should be_nil
          end
        end
      end

      it "prefers a more specific mime type over the weak one" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/x.CR2")
          file.data = "data".to_slice
          file.mime_type = LibGPhoto2::GP_MIME_RAW
          file.content_type.should eq LibGPhoto2::GP_MIME_CR2
        end
      end

      it "returns the weak mime type when there's nothing better" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/x.zzz")
          file.data = "data".to_slice
          file.mime_type = LibGPhoto2::GP_MIME_RAW
          file.content_type.should eq LibGPhoto2::GP_MIME_RAW
        end
      end

      it "returns the mime type of the preview" do
        with_fake_camera do |camera|
          FakeDriver.preview_mime_type = LibGPhoto2::GP_MIME_PPM
          camera.preview.content_type.should eq LibGPhoto2::GP_MIME_PPM
        end
      end

      it "tells the mime type of the preview by its data, when unknown" do
        with_fake_camera do |camera|
          {
            "\xFF\xD8\xFF\xE0\0\x10JFIF" => LibGPhoto2::GP_MIME_JPEG,
            "\x89PNG\r\n\x1A\n\0\0"      => LibGPhoto2::GP_MIME_PNG,
            "GIF89a\x01\0"               => "image/gif",
            "GIF87a\x01\0"               => "image/gif",
            "MM\0*\0\0"                  => LibGPhoto2::GP_MIME_TIFF,
            "BM\x36\0\0\0"               => LibGPhoto2::GP_MIME_BMP,
            "II*\0\x08\0"                => LibGPhoto2::GP_MIME_TIFF,
            "P6\n2 2\n255\n"             => LibGPhoto2::GP_MIME_PPM,
            "P5 2 2 255 "                => LibGPhoto2::GP_MIME_PGM,
          }.each do |data, type|
            FakeDriver.preview_data = data
            camera.preview.content_type.should eq type
          end
        end
      end

      it "does not tell the mime type of the preview by its placeholder name" do
        with_fake_camera do |camera|
          ["preview", "P7\n", "P6", ""].each do |data|
            FakeDriver.preview_data = data
            camera.preview.content_type.should be_nil
          end
        end
      end

      it "does not raise for closed previews" do
        with_fake_camera do |camera|
          FakeDriver.preview_data = "\xFF\xD8\xFF\xE0"
          preview = camera.preview
          preview.close
          preview.content_type.should be_nil

          FakeDriver.preview_mime_type = LibGPhoto2::GP_MIME_PPM
          preview = camera.preview
          preview.close
          preview.content_type.should eq LibGPhoto2::GP_MIME_PPM
        end
      end

      it "tells the mime type of the camera file formats by the extension" do
        with_directory_camera do |camera|
          {
            "MVI_0001.MOV" => LibGPhoto2::GP_MIME_QUICKTIME,
            "GL010001.LRV" => "video/mp4",
            "IMG_0001.TIF" => LibGPhoto2::GP_MIME_TIFF,
            "DSC_0001.NRW" => "image/x-nikon-nrw",
            "SDIM0001.X3F" => "image/x-sigma-x3f",
            "DSCF0001.MPO" => LibGPhoto2::GP_MIME_MPO,
          }.each do |name, type|
            camera.blob("/DCIM/#{name}").content_type.should eq type
          end
        end
      end

      it "caches the file info not being supported" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, info_error: LibGPhoto2::GP_ERROR_NOT_SUPPORTED)
          file = camera.blob("/DCIM/a.jpg")
          2.times { file.content_type.should eq LibGPhoto2::GP_MIME_JPEG }
          stub.info_lookups.should eq 1
        end
      end

      it "retries the file info lookup after the other errors" do
        [LibGPhoto2::GP_ERROR_IO, LibGPhoto2::GP_ERROR_FILE_NOT_FOUND].each do |error|
          with_directory_camera do |camera|
            stub = stub_file_read(camera, "hello".to_slice, info_error: error)
            file = camera.blob("/DCIM/a.jpg")
            2.times { file.content_type.should eq LibGPhoto2::GP_MIME_JPEG }
            stub.info_lookups.should eq 2
          end
        end
      end

      it "forgets the file info of deleted files" do
        with_directory_camera do |camera|
          stub = stub_file_read(camera, "hello".to_slice, reported_size: 5_u64, reported_type: "image/png")
          file = camera.blob("/DCIM/a.jpg")
          file.content_type.should eq "image/png"
          file.delete
          # Gone from the listing, so it's not looked up anymore
          file.content_type.should eq LibGPhoto2::GP_MIME_JPEG
          stub.info_lookups.should eq 1
        end
      end

      it "does not ignore cancellation while looking up the file info" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 5_u64)
          camera.context.cancel_callback = -> { true }

          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").content_type
          end
          error.code.should eq LibGPhoto2::GP_ERROR_CANCEL
        end
      end

      it "does not ignore callback exceptions while looking up the file info" do
        with_directory_camera do |camera|
          stub_file_read(camera, "hello".to_slice, reported_size: 5_u64)
          camera.context.cancel_callback = -> {
            raise GPhoto2::Error.from_code(LibGPhoto2::GP_ERROR_IO) unless camera.nil?
            false
          }

          error = expect_raises(GPhoto2::Error) do
            camera.blob("/DCIM/a.jpg").content_type
          end
          error.code.should eq LibGPhoto2::GP_ERROR_IO
        end
      end
    end

    it "compares by camera and path" do
      with_directory_camera do |camera|
        camera.blob("/DCIM/a.jpg").should eq camera.blob("DCIM/a.jpg")
        camera.blob("/DCIM/a.jpg").should_not eq camera.blob("DCIM/sub/b.jpg")
      end
    end

    it "hashes by camera and path" do
      with_directory_camera do |camera|
        Set{camera.blob("/DCIM/a.jpg"), camera.blob("DCIM/a.jpg")}.size.should eq 1
      end
    end

    it "compares previews by identity" do
      with_directory_camera do |camera|
        preview = CameraFile.new(camera)
        preview.should eq preview
        preview.should_not eq CameraFile.new(camera)
        preview.should_not eq CameraFile.new(camera, CameraFile::PREVIEW_FILENAME)
        CameraFile.new(camera, CameraFile::PREVIEW_FILENAME).should_not eq preview
        Set{preview, preview, CameraFile.new(camera)}.size.should eq 2
      end
    end

    describe "#data=" do
      it "replaces previously read data" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          String.new(file.to_slice).should eq "hello"

          file.data = "bye".to_slice
          file.size.should eq 3
          String.new(file.to_slice).should eq "bye"
        end
      end
    end

    describe "#close" do
      it "keeps the file alive while referenced by libgphoto2" do
        with_directory_camera do |camera|
          file = CameraFile.new(camera, "/DCIM/new.jpg")
          file.data = "abc".to_slice

          ptr = file.ptr
          GPhoto2.check! LibGPhoto2.gp_file_ref(ptr)
          file.close

          GPhoto2.check! LibGPhoto2.gp_file_get_data_and_size(ptr, out data, out size)
          String.new(data, size).should eq "abc"
          GPhoto2.check! LibGPhoto2.gp_file_unref(ptr)
        end
      end

      it "discards previously read data" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.to_slice
          file.close
          file.@data_and_size.should be_nil
        end
      end

      it "makes the previews raise instead of returning no data" do
        with_fake_camera do |camera|
          file = camera.preview
          file.close
          expect_raises(GPhoto2::Exception, "Preview file has been closed") do
            file.to_slice
          end
          expect_raises(GPhoto2::Exception, "Preview file has been closed") do
            file.write_to(IO::Memory.new)
          end
        end
      end
    end

    describe "#inspect" do
      it "returns the file path" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.inspect.should eq %(#<GPhoto2::CameraFile path="/DCIM/a.jpg">)
          file.pretty_inspect.should eq file.inspect
          CameraFile.new(camera).inspect.should eq %(#<GPhoto2::CameraFile path="capture_preview.jpg" preview>)
        end
      end
    end

    describe "#to_s" do
      it "returns the file path" do
        with_directory_camera do |camera|
          file = camera.blob("/DCIM/a.jpg")
          file.to_s.should eq "/DCIM/a.jpg"
          "#{file}".should eq "/DCIM/a.jpg"
        end
      end
    end
  end
end
