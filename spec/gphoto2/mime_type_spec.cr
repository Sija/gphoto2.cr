require "../spec_helper"

module GPhoto2
  describe MimeType do
    describe ".normalize" do
      it "lowercases and strips the parameters" do
        MimeType.normalize(" Image/JPEG ; q=1").should eq "image/jpeg"
      end

      it "returns nil for the unknown mime types" do
        MimeType::UNKNOWN.each do |type|
          MimeType.normalize(type).should be_nil
          MimeType.normalize(type.upcase).should be_nil
        end
      end

      it "returns nil for the malformed mime types" do
        ["", "image", "image/", "/jpeg", "image/*", "image/jpeg/x", "im age/jpeg"].each do |type|
          MimeType.normalize(type).should be_nil
        end
      end

      it "returns nil for the non-ASCII mime types" do
        MimeType.normalize("image/jpeİg").should be_nil
        MimeType.normalize(String.new("image/\xFF\xFE".to_slice)).should be_nil
      end
    end

    describe ".fits?" do
      it "tells whether the mime type fits within libgphoto2" do
        MimeType.fits?("image/#{"x" * 57}").should be_true
        MimeType.fits?("image/#{"x" * 58}").should be_false
      end
    end

    describe ".from_filename?" do
      it "tells the mime type of the camera file formats" do
        MimeType.from_filename?("IMG_0001.CR2").should eq LibGPhoto2::GP_MIME_CR2
        MimeType.from_filename?(Path.posix("/DCIM/MVI_0001.MOV")).should eq LibGPhoto2::GP_MIME_QUICKTIME
        MimeType.from_filename?("PICT0001.MRW").should eq "image/x-minolta-mrw"
        MimeType.from_filename?("A001C001.MXF").should eq "application/mxf"
      end

      it "returns nil when it can't be told" do
        # The last one is a hidden file, without an extension
        ["index.html", "a.zzz", "a", "a.", ".jpg"].each do |name|
          MimeType.from_filename?(name).should be_nil
        end
      end
    end

    describe ".from_data?" do
      it "tells the mime type of the image formats by the leading bytes" do
        {
          Bytes[0xFF, 0xD8, 0xFF, 0xE0]                                        => LibGPhoto2::GP_MIME_JPEG,
          Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]                => LibGPhoto2::GP_MIME_PNG,
          "GIF87a".to_slice                                                    => "image/gif",
          "GIF89a".to_slice                                                    => "image/gif",
          "II*\0".to_slice                                                     => LibGPhoto2::GP_MIME_TIFF,
          "MM\0*".to_slice                                                     => LibGPhoto2::GP_MIME_TIFF,
          "BM".to_slice                                                        => LibGPhoto2::GP_MIME_BMP,
          "RIFF\x24\0\0\0WEBPVP8 ".to_slice                                    => "image/webp",
          Bytes[0, 0, 0, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A] => "image/jp2",
          Bytes[0xFF, 0x4F, 0xFF, 0x51]                                        => "image/x-jp2-codestream",
          "\0\0\0\x18ftypmp42\0\0\0\0".to_slice                                => "video/mp4",
          "\0\0\0\x20ftypisom\0\0\x02\0".to_slice                              => "video/mp4",
          "\0\0\0\x18ftypheic\0\0\0\0".to_slice                                => "image/heic",
          "\0\0\0\x18ftypmif1\0\0\0\0".to_slice                                => "image/heif",
          "\0\0\0\x1Cftypavif\0\0\0\0".to_slice                                => "image/avif",
          "\0\0\0\x20ftypavis\0\0\0\0".to_slice                                => "image/avif",
          "\0\0\0\x18ftyp3gp5\0\0\0\0".to_slice                                => "video/3gpp",
          "\0\0\0\x20ftypM4A \0\0\0\0".to_slice                                => "audio/mp4",
          "\0\0\0\x18ftyphevc\0\0\0\0".to_slice                                => "image/heic-sequence",
          "\0\0\0\x14ftypqt  \0\0\x02\0".to_slice                              => LibGPhoto2::GP_MIME_QUICKTIME,
        }.each do |data, type|
          MimeType.from_data?(data).should eq type
        end
      end

      it "tells the mime type of the Netpbm formats by the leading bytes" do
        {
          "P1\n" => "image/x-portable-bitmap",
          "P2\n" => LibGPhoto2::GP_MIME_PGM,
          "P3 "  => LibGPhoto2::GP_MIME_PPM,
          "P4\n" => "image/x-portable-bitmap",
          "P5\r" => LibGPhoto2::GP_MIME_PGM,
          "P6\t" => LibGPhoto2::GP_MIME_PPM,
        }.each do |data, type|
          MimeType.from_data?(data.to_slice).should eq type
        end
        MimeType.from_data?("P6\n2 2\n255\n".to_slice).should eq LibGPhoto2::GP_MIME_PPM
      end

      it "returns nil when it can't be told" do
        # The last ones are RIFF and ISO base media of other formats (i.e. WAV,
        # CR3 and Sony XAVC), or cut short
        [
          "", "P6", "P6x", "P7\n", "preview",
          "RIFF\x24\0\0\0WAVE", "RIFF\x24\0\0\0WEB",
          "\0\0\0\x18ftypcrx ", "\0\0\0\x18ftypXAVC", "\0\0\0\x18ftypmp4",
        ].each do |data|
          MimeType.from_data?(data.to_slice).should be_nil
        end
      end
    end
  end
end
