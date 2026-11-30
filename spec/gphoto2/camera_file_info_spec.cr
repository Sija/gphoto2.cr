require "../spec_helper"

module GPhoto2
  private def self.file_info_with_type(type : String, fields : CameraFileInfo::Fields = :type)
    chars = StaticArray(LibC::Char, 64).new(0)
    chars.to_slice.copy_from(type.to_slice)
    LibGPhoto2::CameraFileInfoFile.new(fields: fields, type: chars)
  end

  describe CameraFileInfo::File do
    describe "#mtime" do
      it "returns the modification time" do
        info = LibGPhoto2::CameraFileInfoFile.new(fields: CameraFileInfo::Fields::Mtime, mtime: 1_000_000)
        CameraFileInfo::File.new(pointerof(info)).mtime.should eq Time.unix(1_000_000)
      end

      it "returns nil when not set" do
        info = LibGPhoto2::CameraFileInfoFile.new(mtime: 1_000_000)
        CameraFileInfo::File.new(pointerof(info)).mtime.should be_nil
      end

      it "returns nil for timestamps out of range" do
        info = LibGPhoto2::CameraFileInfoFile.new(fields: CameraFileInfo::Fields::Mtime, mtime: Int64::MAX)
        CameraFileInfo::File.new(pointerof(info)).mtime.should be_nil
      end
    end

    describe "#readable? and #removable?" do
      it "return the permissions" do
        info = LibGPhoto2::CameraFileInfoFile.new(fields: CameraFileInfo::Fields::Permissions, permissions: LibGPhoto2::CameraFilePermissions::Read)
        file = CameraFileInfo::File.new(pointerof(info))
        file.readable?.should be_true
        file.removable?.should be_false
      end

      it "return nil when not set" do
        info = LibGPhoto2::CameraFileInfoFile.new(permissions: LibGPhoto2::CameraFilePermissions::All)
        file = CameraFileInfo::File.new(pointerof(info))
        file.readable?.should be_nil
        file.removable?.should be_nil
      end
    end

    describe "#width and #height" do
      it "return the dimensions" do
        info = LibGPhoto2::CameraFileInfoFile.new(fields: CameraFileInfo::Fields::Width | CameraFileInfo::Fields::Height, width: 640, height: 480)
        file = CameraFileInfo::File.new(pointerof(info))
        file.width.should eq 640
        file.height.should eq 480
      end

      it "return nil for values out of range" do
        info = LibGPhoto2::CameraFileInfoFile.new(fields: CameraFileInfo::Fields::Width | CameraFileInfo::Fields::Height, width: UInt32::MAX, height: UInt32::MAX)
        file = CameraFileInfo::File.new(pointerof(info))
        file.width.should be_nil
        file.height.should be_nil
      end
    end
  end

  describe CameraFileInfo::Base do
    describe "#type" do
      it "returns the mime type" do
        info = file_info_with_type("image/jpeg")
        CameraFileInfo::File.new(pointerof(info)).type.should eq "image/jpeg"
      end

      it "returns nil for the unknown mime types" do
        CameraFile::UNKNOWN_MIME_TYPES.each do |type|
          info = file_info_with_type(type)
          CameraFileInfo::File.new(pointerof(info)).type.should be_nil
        end
      end

      it "normalizes the mime type" do
        info = file_info_with_type("Audio/MP4A-LATM; rate=48000")
        CameraFileInfo::File.new(pointerof(info)).type.should eq "audio/mp4a-latm"
      end

      it "returns nil for a malformed mime type" do
        info = file_info_with_type("vnd.ms-excel")
        CameraFileInfo::File.new(pointerof(info)).type.should be_nil
      end

      it "returns nil for an empty mime type" do
        info = file_info_with_type("")
        CameraFileInfo::File.new(pointerof(info)).type.should be_nil
      end

      it "returns nil if not set" do
        info = file_info_with_type("image/jpeg", fields: :none)
        CameraFileInfo::File.new(pointerof(info)).type.should be_nil
      end
    end
  end

  describe CameraFileInfo::Preview do
    describe "#width and #height" do
      it "return nil for values out of range" do
        info = LibGPhoto2::CameraFileInfoPreview.new(fields: CameraFileInfo::Fields::Width | CameraFileInfo::Fields::Height, width: UInt32::MAX, height: UInt32::MAX)
        preview = CameraFileInfo::Preview.new(pointerof(info))
        preview.width.should be_nil
        preview.height.should be_nil
      end
    end
  end
end
