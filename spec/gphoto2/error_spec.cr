require "../spec_helper"

module GPhoto2
  describe Error do
    describe ".from_code" do
      it "builds an error with a message matching the code" do
        error = Error.from_code(LibGPhoto2::GP_ERROR_IO)
        error.code.should eq LibGPhoto2::GP_ERROR_IO
        error.message.should eq "I/O problem"
      end

      it "accepts the code as `Result`" do
        error = Error.from_code(:io)
        error.code.should eq LibGPhoto2::GP_ERROR_IO
        error.message.should eq "I/O problem"
      end
    end

    describe ".new" do
      it "accepts the code as `Result`" do
        error = Error.new("Boom", :camera_busy)
        error.code.should eq LibGPhoto2::GP_ERROR_CAMERA_BUSY
        error.message.should eq "Boom"
      end
    end

    describe "#result" do
      it "returns the code as `Result`" do
        Error.from_code(LibGPhoto2::GP_ERROR_CAMERA_BUSY).result.should eq Result::CAMERA_BUSY
      end

      it "returns the codes specific to the camera drivers as well" do
        Error.new("Boom", -1000).result.value.should eq -1000
      end
    end

    describe "#to_s" do
      it "includes the message and the code" do
        Error.new("Boom", -1).to_s.should eq "Boom (-1)"
      end

      it "includes only the code when there's no message" do
        Error.new(nil, -1).to_s.should eq "(-1)"
        Error.new("", -1).to_s.should eq "(-1)"
      end
    end
  end

  describe InvalidValueError do
    it "is a `GPhoto2::Exception` (rather than an `ArgumentError`)" do
      error = InvalidValueError.new("Invalid name")
      error.should be_a GPhoto2::Exception
      error.should_not be_a ArgumentError
    end

    it "has a generic message by default" do
      InvalidValueError.new.message.should eq "Invalid value"
      InvalidValueError.new(nil).message.should eq "Invalid value"
    end

    it "keeps the cause" do
      cause = ArgumentError.new("Invalid Int32: bogus")
      InvalidValueError.new("Invalid value", cause).cause.should be cause
    end
  end

  describe UnknownSettingError do
    it "is a `GPhoto2::Exception` (rather than a `KeyError`), carrying the setting name" do
      error = UnknownSettingError.new("iso")
      error.should be_a GPhoto2::Exception
      error.should_not be_a KeyError
      error.setting_name.should eq "iso"
      error.message.should eq "Unknown setting: iso"
    end
  end

  describe ReadOnlySettingError do
    it "is a `GPhoto2::Exception` (rather than a `GPhoto2::Error`), carrying the setting name" do
      error = ReadOnlySettingError.new("serialnumber")
      error.should be_a GPhoto2::Exception
      error.should_not be_a Error
      error.setting_name.should eq "serialnumber"
      error.message.should eq "Setting is read-only: serialnumber"
    end
  end

  describe ValuelessSettingError do
    it "is a `GPhoto2::Exception`, carrying the setting name" do
      error = ValuelessSettingError.new("autofocus")
      error.should be_a GPhoto2::Exception
      error.setting_name.should eq "autofocus"
      error.message.should eq "Setting has no value: autofocus"
    end
  end

  describe SettingError do
    it "is the base class of the setting errors" do
      UnknownSettingError.new("iso").should be_a SettingError
      ReadOnlySettingError.new("serialnumber").should be_a SettingError
      ValuelessSettingError.new("autofocus").should be_a SettingError
      TooManyChoicesError.new("shutterspeed").should be_a SettingError
    end

    it "rescues any of the setting errors" do
      {
        UnknownSettingError.new("iso")           => "iso",
        ReadOnlySettingError.new("serialnumber") => "serialnumber",
        ValuelessSettingError.new("autofocus")   => "autofocus",
        TooManyChoicesError.new("shutterspeed")  => "shutterspeed",
      }.each do |error, name|
        raise error
      rescue ex : SettingError
        ex.setting_name.should eq name
      end
    end
  end

  describe PreviewFileError do
    it "is a `GPhoto2::Exception` (rather than a `GPhoto2::Error`)" do
      error = PreviewFileError.new
      error.should be_a GPhoto2::Exception
      error.should_not be_a Error
    end
  end

  describe ClosedError do
    it "is a `GPhoto2::Exception` (rather than a `GPhoto2::Error`)" do
      error = ClosedError.new
      error.should be_a GPhoto2::Exception
      error.should_not be_a Error
    end
  end

  describe TooManyChoicesError do
    it "is a `SettingError` (rather than a `GPhoto2::Error`), carrying the setting name" do
      error = TooManyChoicesError.new("shutterspeed")
      error.should be_a SettingError
      error.should_not be_a Error
      error.setting_name.should eq "shutterspeed"
      error.message.should eq "Setting has too many choices: shutterspeed"
    end
  end

  describe RootFolderError do
    it "is a `GPhoto2::Exception`" do
      RootFolderError.new.should be_a GPhoto2::Exception
    end
  end

  describe NoDevicesError do
    it "has a default message" do
      NoDevicesError.new.message.should eq "No devices detected"
    end
  end
end
