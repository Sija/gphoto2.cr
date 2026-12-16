require "../spec_helper"

module GPhoto2
  describe Result do
    it "represents every libgphoto2 result code" do
      {% for name in LibGPhoto2.constants.select { |constant| constant == "GP_OK" || constant.starts_with?("GP_ERROR") } %}
        Result.from_value?(LibGPhoto2::{{ name.id }})
          .should eq Result::{{ name.stringify.gsub(/^GP_(ERROR_)?/, "").id }}
      {% end %}
    end

    it "is named after the libgphoto2 result codes" do
      Result::CAMERA_BUSY.value.should eq LibGPhoto2::GP_ERROR_CAMERA_BUSY
      Result.new(LibGPhoto2::GP_ERROR_CAMERA_BUSY).camera_busy?.should be_true
    end

    it "holds the codes specific to the camera drivers" do
      result = Result.new(-1000)
      result.value.should eq -1000
      result.ok?.should be_false
      result.not_found?.should be_false
    end

    describe "#failure?" do
      it "returns true for any error" do
        Result::ERROR.failure?.should be_true
        Result::IO.failure?.should be_true
        Result.new(-1000).failure?.should be_true
      end

      it "returns false for `OK`" do
        Result::OK.failure?.should be_false
      end

      it "returns false for the non-negative values" do
        Result.new(3).failure?.should be_false
      end
    end

    describe "#error?" do
      it "returns true for the generic error only" do
        Result::ERROR.error?.should be_true
        Result::IO.error?.should be_false
      end
    end

    describe "#not_found?" do
      it "returns true for a missing file or directory" do
        Result::FILE_NOT_FOUND.not_found?.should be_true
        Result::DIRECTORY_NOT_FOUND.not_found?.should be_true
      end

      it "returns false for an unknown model" do
        Result::MODEL_NOT_FOUND.not_found?.should be_false
      end
    end

    describe "#already_exists?" do
      it "returns true for an existing file or directory" do
        Result::FILE_EXISTS.already_exists?.should be_true
        Result::DIRECTORY_EXISTS.already_exists?.should be_true
        Result::IO.already_exists?.should be_false
      end
    end

    describe "#device_claimed?" do
      it "returns true for a device claimed by another process" do
        Result::IO_USB_CLAIM.device_claimed?.should be_true
        Result::IO_LOCK.device_claimed?.should be_true
        Result::CAMERA_BUSY.device_claimed?.should be_false
      end
    end

    describe "#description" do
      it "returns the libgphoto2 description" do
        Result::IO.description.should eq "I/O problem"
      end
    end
  end
end
