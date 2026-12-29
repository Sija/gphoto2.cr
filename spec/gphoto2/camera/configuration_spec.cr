require "../../spec_helper"

module GPhoto2
  private def self.with_configured_camera(&)
    with_fake_camera do |camera|
      FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "100", %w[100 200 400])
      FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John")
      FakeDriver.settings["flash"] = FakeDriver::Setting.new(:toggle, "0")
      FakeDriver.settings["serialnumber"] = FakeDriver::Setting.new(:text, "SN123", readonly: true)
      yield camera
    end
  end

  describe Camera::Configuration do
    describe "#config" do
      it "returns a flat hash of widgets" do
        with_configured_camera do |camera|
          camera.config.keys.should eq %w[iso owner flash serialnumber]
          camera.config["iso"].should be_a CameraWidget::Radio
        end
      end

      it "is memoized" do
        with_configured_camera do |camera|
          camera.config
          camera.config
          FakeDriver.calls[:get_config].should eq 1
        end
      end
    end

    describe "#window" do
      it "raises when the driver does not report the configuration" do
        with_fake_camera do |camera|
          FakeDriver.config_untouched = true
          expect_raises(GPhoto2::Error, "Camera did not report its configuration") do
            camera.window
          end
        end
      end

      it "returns the root widget" do
        with_configured_camera do |camera|
          camera.window.name.should eq "main"
        end
      end
    end

    describe "#[]" do
      it "returns widget by key" do
        with_configured_camera do |camera|
          camera[:iso].value.should eq "100"
          camera["owner"].value.should eq "John"
          camera[:missing]?.should be_nil
          expect_raises(UnknownSettingError, "Unknown setting: missing") { camera[:missing] }
        end
      end
    end

    describe "#read_config" do
      it "returns the value of the block, without reading the whole configuration" do
        with_configured_camera do |camera|
          value = camera.read_config(:iso) do |widget|
            {widget.name, widget.value, widget.as_radio.choices}
          end
          value.should eq({"iso", "100", %w[100 200 400]})
          camera.read_config("owner", &.value).should eq "John"

          FakeDriver.calls[:get_config].should eq 0
          FakeDriver.calls[:get_single_config].should eq 2
        end
      end

      it "returns nil when the block does, yielding just once" do
        with_configured_camera do |camera|
          yields = 0
          value = camera.read_config(:iso) do
            yields += 1
            nil
          end
          value.should be_nil
          yields.should eq 1
          FakeDriver.calls[:get_config].should eq 0
        end
      end

      it "keeps the configuration held locally, along with the unsaved changes" do
        with_configured_camera do |camera|
          iso = camera[:iso]
          camera[:iso] = 400
          # Changed on the camera itself, since read
          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")

          camera.read_config(:iso, &.value).should eq "200"

          camera[:iso].should be iso
          camera[:iso].value.should eq "400"
          camera.dirty?.should be_true
          FakeDriver.calls[:get_config].should eq 1
        end
      end

      it "closes the widget once the block returns" do
        with_configured_camera do |camera|
          widget = camera.read_config(:iso, &.itself)
          expect_raises(ClosedError, "Widget has been closed") { widget.value }
        end
      end

      it "closes the widget when the block raises" do
        with_configured_camera do |camera|
          widget = nil
          expect_raises(::Exception, "read failed") do
            camera.read_config(:iso) do |setting|
              widget = setting
              raise "read failed"
            end
          end
          expect_raises(ClosedError, "Widget has been closed") { widget.not_nil!.value }
        end
      end

      it "raises for the unknown settings, without yielding" do
        with_configured_camera do |camera|
          yielded = false
          expect_raises(UnknownSettingError, "Unknown setting: missing") do
            camera.read_config(:missing) { yielded = true }
          end
          yielded.should be_false
          camera.context.last_error.should be_nil
        end
      end

      it "raises for the names containing a null byte" do
        with_configured_camera do |camera|
          expect_raises(InvalidValueError, "Invalid setting name: ") do
            camera.read_config("iso\0", &.value)
          end
          FakeDriver.calls[:get_single_config].should eq 0
        end
      end

      it "reads the settings from the whole configuration when not found on their own" do
        with_configured_camera do |camera|
          FakeDriver.settings["autofocus"] = FakeDriver::Setting.new(:button)
          # Makes libgphoto2 emulate it, which doesn't support the buttons
          camera.wrapped.functions.value.get_single_config = nil

          camera[:iso] = 400
          camera.read_config(:iso, &.value).should eq "100"

          widget = camera.read_config(:autofocus, &.itself)
          widget.should be_a CameraWidget::Button
          expect_raises(ClosedError, "Widget has been closed") { widget.readonly? }

          camera[:iso].value.should eq "400"
          camera.dirty?.should be_true
        end
      end

      it "raises when the driver does not support configuration" do
        with_configured_camera do |camera|
          functions = camera.wrapped.functions
          functions.value.get_config = nil
          functions.value.get_single_config = nil

          error = expect_raises(GPhoto2::Error) { camera.read_config(:iso, &.value) }
          error.result.not_supported?.should be_true
        end
      end

      it "reads the settings from the whole configuration when the driver fails to report them on their own" do
        with_configured_camera do |camera|
          camera[:iso] = 400
          FakeDriver.single_config_untouched = true
          camera.read_config(:iso, &.value).should eq "100"
          FakeDriver.calls[:get_config].should eq 2

          camera[:iso].value.should eq "400"
          camera.dirty?.should be_true
        end
      end

      it "raises when the driver does not report the setting" do
        with_configured_camera do |camera|
          FakeDriver.config_untouched = true
          expect_raises(GPhoto2::Error, "Camera did not report its configuration") do
            camera.read_config(:iso, &.value)
          end
        end
      end
    end

    describe "#[]=" do
      it "raises for widgets without a value" do
        with_configured_camera do |camera|
          FakeDriver.settings["autofocus"] = FakeDriver::Setting.new(:button)
          camera.reload
          expect_raises(ValuelessSettingError, "Setting has no value: autofocus") do
            camera[:autofocus] = 1
          end
          camera.dirty?.should be_false
        end
      end

      it "marks configuration as dirty" do
        with_configured_camera do |camera|
          camera.dirty?.should be_false
          camera[:iso] = 400
          camera.dirty?.should be_true
          camera[:iso].value.should eq "400"
        end
      end

      it "raises for read-only widgets, leaving them unchanged" do
        with_configured_camera do |camera|
          expect_raises(ReadOnlySettingError, "Setting is read-only: serialnumber") do
            camera[:serialnumber] = "SN456"
          end
          camera[:serialnumber].value.should eq "SN123"
          camera.dirty?.should be_false
        end
      end
    end

    describe "#save" do
      it "saves the values set to the ones held locally" do
        with_configured_camera do |camera|
          camera.config
          # Changed on the camera itself, since read
          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")

          camera[:iso] = 100
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "100"

          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
          camera.update(iso: 100)
          FakeDriver.settings["iso"].value.should eq "100"

          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
          camera << camera[:iso]
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "saves the configuration only when dirty" do
        with_configured_camera do |camera|
          camera.save.should be_false
          FakeDriver.calls[:set_config].should eq 0
          FakeDriver.calls[:get_config].should eq 0

          camera.config
          camera.save.should be_false
          FakeDriver.calls[:set_config].should eq 0

          camera[:iso] = 200
          camera.save.should be_true
          camera.dirty?.should be_false
          FakeDriver.settings["iso"].value.should eq "200"
          FakeDriver.calls[:set_config].should eq 1
        end
      end

      it "keeps the values the driver failed to save pending" do
        with_configured_camera do |camera|
          FakeDriver.failing_setting = "owner"
          camera[:iso].value = "400"
          camera[:owner].value = "Jane"
          camera[:flash].value = true

          expect_raises(GPhoto2::Error) { camera.save }
          FakeDriver.settings["iso"].value.should eq "400"
          camera.dirty?.should be_true

          FakeDriver.failing_setting = nil
          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          FakeDriver.settings["flash"].value.should eq "1"
          # Already saved values aren't saved again
          FakeDriver.settings["iso"].value.should eq "200"
          camera.dirty?.should be_false
        end
      end

      it "isn't dirty anymore when the driver saved all of the values despite failing" do
        with_configured_camera do |camera|
          # Fails on the setting it already holds, after saving the others
          FakeDriver.failing_setting = "owner"
          camera[:iso] = 400
          camera[:owner] = "John"

          expect_raises(GPhoto2::Error) { camera.save }
          FakeDriver.settings["iso"].value.should eq "400"
          camera.dirty?.should be_false
          camera.save.should be_false
          FakeDriver.calls[:set_config].should eq 1
        end
      end

      it "keeps all of the values pending when the config can't be read" do
        with_configured_camera do |camera|
          FakeDriver.failing_setting = "owner"
          camera[:iso].value = "400"
          camera[:owner].value = "Jane"
          FakeDriver.config_untouched = true

          # The original error, rather than the one of reading the config
          expect_raises(GPhoto2::Error, "I/O problem") { camera.save }
          camera.dirty?.should be_true

          FakeDriver.failing_setting = nil
          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          FakeDriver.settings["iso"].value.should eq "400"
        end
      end
    end

    describe "#dirty?" do
      it "tracks the values changed on the widgets directly" do
        with_configured_camera do |camera|
          camera.dirty?.should be_false
          camera[:iso].value = "400"
          camera.dirty?.should be_true

          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "400"
          camera.dirty?.should be_false
        end
      end

      it "tracks the radio cursor moves" do
        with_configured_camera do |camera|
          camera[:iso].as_radio >> 1
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      it "does not load the config" do
        with_configured_camera do |camera|
          camera.dirty?.should be_false
          FakeDriver.calls[:get_config].should eq 0
        end
      end
    end

    describe "#update" do
      it "raises for unknown settings, reverting the values set" do
        with_configured_camera do |camera|
          expect_raises(UnknownSettingError, "Unknown setting: nope") do
            camera.update(iso: 400, nope: "bogus")
          end
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "reverts the values set when any of them is invalid" do
        with_configured_camera do |camera|
          expect_raises(InvalidValueError) do
            camera.update(iso: 400, owner: "Jane", flash: "bogus")
          end
          camera[:iso].value.should eq "100"
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false

          # The reverted values must not be saved implicitly later on
          camera.capture
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "reverts the values set when any of them is read-only" do
        with_configured_camera do |camera|
          expect_raises(ReadOnlySettingError, "Setting is read-only: serialnumber") do
            camera.update(iso: 400, serialnumber: "SN456")
          end
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
          FakeDriver.calls[:set_config].should eq 0
        end
      end

      it "restores the changed flags of the reverted values" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          expect_raises(InvalidValueError) do
            camera.update(iso: 400, owner: "Jim", flash: "bogus")
          end
          # Drivers save the widgets flagged as changed
          LibGPhoto2.gp_widget_changed(camera[:iso]).should eq 0
          LibGPhoto2.gp_widget_changed(camera[:owner]).should eq 1
        end
      end

      it "does not save the reverted values along with subsequent changes" do
        with_configured_camera do |camera|
          expect_raises(InvalidValueError) do
            camera.update(iso: 400, flash: "bogus")
          end
          # i.e. a value changing on the camera on its own
          FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")

          camera.update(owner: "Jane")
          FakeDriver.settings["owner"].value.should eq "Jane"
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      it "keeps the unsaved changes made before" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          expect_raises(InvalidValueError) do
            camera.update(iso: 400, flash: "bogus")
          end
          camera[:iso].value.should eq "100"
          camera[:owner].value.should eq "Jane"
          camera.dirty?.should be_true
        end
      end

      it "updates and saves given attributes" do
        with_configured_camera do |camera|
          camera.update(iso: 400, owner: "Jane").should be_true
          FakeDriver.settings["iso"].value.should eq "400"
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "accepts a hash" do
        with_configured_camera do |camera|
          camera.update({"flash" => true})
          FakeDriver.settings["flash"].value.should eq "1"
        end
      end
    end

    describe "#reload" do
      it "returns saved date values" do
        with_configured_camera do |camera|
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
          camera.reload
          camera[:datetime] = Time.unix(0)
          camera.save
          camera.reload
          camera[:datetime].value.should eq Time.unix(0)
        end
      end

      it "discards unsaved changes" do
        with_configured_camera do |camera|
          camera[:iso] = 400
          camera.reload
          camera.dirty?.should be_false
          camera[:iso].value.should eq "100"
        end
      end

      it "keeps previously returned widgets usable" do
        with_configured_camera do |camera|
          window = camera.window
          iso = camera[:iso]
          camera.reload

          window.ptr?.should be_truthy
          iso.value.should eq "100"
        end
      end

      it "updates the previously returned widgets in place" do
        with_configured_camera do |camera|
          iso = camera[:iso]
          FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "400", %w[100 200 400])
          camera.reload
          camera[:iso].should be iso
          iso.value.should eq "400"
        end
      end

      it "updates the range widgets with NaN increment in place" do
        with_configured_camera do |camera|
          FakeDriver.settings["zoom"] = FakeDriver::Setting.new(:range, "1", range: {1f32, 3f32, Float32::NAN})
          camera.reload
          zoom = camera[:zoom]
          FakeDriver.settings["zoom"] = FakeDriver.settings["zoom"].copy_with(value: "3")
          camera.reload
          camera[:zoom].should be zoom
          zoom.value.should eq 3
        end
      end

      it "replaces the range widgets when their range has changed" do
        with_configured_camera do |camera|
          FakeDriver.settings["zoom"] = FakeDriver::Setting.new(:range, "1", range: {1f32, 3f32, 1f32})
          camera.reload
          zoom = camera[:zoom]
          FakeDriver.settings["zoom"] = FakeDriver.settings["zoom"].copy_with(range: {1f32, 5f32, 1f32})
          camera.reload
          camera[:zoom].should_not be zoom
          camera[:zoom].as_range.range.should eq 1f32..5f32
        end
      end

      it "replaces the widgets when their order has changed" do
        with_configured_camera do |camera|
          camera.config.keys.first.should eq "iso"
          iso = FakeDriver.settings.delete("iso").not_nil!
          FakeDriver.settings["iso"] = iso
          camera.reload
          camera.config.keys.last.should eq "iso"
          camera.window.children.first.children.last.name.should eq "iso"
        end
      end

      it "replaces the widgets when the read-only flag of their section has changed" do
        with_configured_camera do |camera|
          camera.window.children.first.readonly?.should be_false
          FakeDriver.section_readonly = true
          camera.reload
          camera.window.children.first.readonly?.should be_true
        end
      end

      it "replaces the widgets when their labels have changed" do
        with_configured_camera do |camera|
          camera[:owner].label.should eq "owner"
          FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(label: "Owner Name")
          camera.reload
          camera[:owner].label.should eq "Owner Name"
        end
      end

      it "keeps the unsaved changes when reading fails" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          FakeDriver.config_untouched = true
          expect_raises(GPhoto2::Error) { camera.reload }

          FakeDriver.config_untouched = false
          camera.dirty?.should be_true
          camera[:owner].value.should eq "Jane"
        end
      end
    end

    describe "#reload(key)" do
      it "reads just the given setting, updating its widget in place" do
        with_configured_camera do |camera|
          iso = camera[:iso]
          FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "400", %w[100 200 400])
          camera[:iso].value.should eq "100"

          camera.reload(:iso).should be iso
          iso.value.should eq "400"
          camera.dirty?.should be_false
          FakeDriver.calls[:get_config].should eq 1
          FakeDriver.calls[:get_single_config].should eq 1
        end
      end

      it "discards the unsaved change of the given setting only" do
        with_configured_camera do |camera|
          camera[:iso] = 400
          camera[:owner] = "Jane"
          camera.reload("iso").value.should eq "100"

          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "updates the values of all types" do
        with_configured_camera do |camera|
          FakeDriver.settings["zoom"] = FakeDriver::Setting.new(:range, "1.5")
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
          camera.config
          FakeDriver.settings["zoom"] = FakeDriver::Setting.new(:range, "2.5")
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2021-01-02T03:04:05Z")
          FakeDriver.settings["flash"] = FakeDriver::Setting.new(:toggle, "2")
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "")

          camera.reload(:zoom).value.should eq 2.5
          camera.reload(:datetime).value.should eq Time.utc(2021, 1, 2, 3, 4, 5)
          camera.reload(:flash).value.should eq 2
          camera.reload(:owner).raw_value.should eq ""
          camera.dirty?.should be_false
          FakeDriver.calls[:get_config].should eq 1
        end
      end

      it "updates the choices, keeping the other unsaved changes" do
        with_configured_camera do |camera|
          camera[:iso] = 400
          camera[:owner] = "Jane"
          FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "800", %w[800 1600])

          camera.reload(:iso).as_radio.choices.should eq %w[800 1600]
          camera[:iso].value.should eq "800"
          camera[:owner].value.should eq "Jane"
          camera.save
          FakeDriver.settings["iso"].value.should eq "800"
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "updates the read-only flag of all of the wrappers of the widget" do
        with_configured_camera do |camera|
          owner = camera.window.flatten["owner"]
          owner.readonly?.should be_false
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John", readonly: true)
          camera.reload(:owner).readonly?.should be_true
          owner.readonly?.should be_true
        end
      end

      it "updates the read-only flag in place" do
        with_configured_camera do |camera|
          owner = camera[:owner]
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John", readonly: true)
          camera.reload(:owner).should be owner
          owner.readonly?.should be_true

          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John")
          camera.reload(:owner).should be owner
          owner.readonly?.should be_false
          FakeDriver.calls[:get_config].should eq 1
        end
      end

      it "picks up the settings which appeared since" do
        with_configured_camera do |camera|
          camera.config
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:text, "Auto")
          camera.reload(:mode).value.should eq "Auto"
        end
      end

      it "raises for unknown settings, and the ones gone since" do
        with_configured_camera do |camera|
          camera.config
          FakeDriver.settings.delete("owner")
          expect_raises(UnknownSettingError, "Unknown setting: owner") { camera.reload(:owner) }
          camera[:owner]?.should be_nil
          expect_raises(UnknownSettingError, "Unknown setting: nope") { camera.reload(:nope) }
        end
      end

      it "reads the configuration once when not read yet" do
        with_configured_camera do |camera|
          camera.reload(:iso).value.should eq "100"
          FakeDriver.calls[:get_config].should eq 1
          FakeDriver.calls[:get_single_config].should eq 0
        end
      end

      it "reads the whole configuration when the driver fails to report the setting" do
        with_configured_camera do |camera|
          camera.config
          FakeDriver.single_config_untouched = true
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane")
          camera.reload(:owner).value.should eq "Jane"

          FakeDriver.settings.delete("owner")
          expect_raises(UnknownSettingError, "Unknown setting: owner") do
            camera.reload(:owner)
          end
        end
      end
    end

    describe "#<<" do
      it "marks configuration as dirty" do
        with_configured_camera do |camera|
          iso = camera[:iso].as_radio
          iso.value = "200"
          camera << iso
          camera.dirty?.should be_true
          camera.save
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      it "copies the value of a foreign widget" do
        with_configured_camera do |camera|
          widget = build_widget(:text, "owner")
          widget.value = "Jane"
          camera << widget
          camera.save
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "raises for unknown widget" do
        with_configured_camera do |camera|
          expect_raises(UnknownSettingError, "Unknown setting: unknown") do
            camera << build_widget(:text, "unknown")
          end
        end
      end

      it "raises `InvalidValueError` for the values invalid for the own widget, leaving it unchanged" do
        with_configured_camera do |camera|
          # Of a different type than the own widget (i.e. one of another camera)
          widget = build_widget(:text, "flash")
          widget.value = "maybe"
          expect_raises(InvalidValueError) do
            camera << widget
          end
          camera[:flash].value.should eq 0
          camera.dirty?.should be_false
        end
      end

      it "raises for read-only widgets, leaving them unchanged" do
        with_configured_camera do |camera|
          widget = build_widget(:text, "serialnumber")
          widget.value = "SN456"
          expect_raises(ReadOnlySettingError, "Setting is read-only: serialnumber") do
            camera << widget
          end
          camera[:serialnumber].value.should eq "SN123"
          camera.dirty?.should be_false
        end
      end
    end

    describe "#preserving_config" do
      it "restores the values changed on the camera before the block" do
        with_configured_camera do |camera|
          camera.config
          FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "200", %w[100 200 400])
          camera.preserving_config { camera.update(iso: 400) }
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      it "leaves the values changed on the camera before the block alone" do
        with_configured_camera do |camera|
          camera.config
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Bob")
          camera.preserving_config { camera[:iso] = 400 }
          FakeDriver.settings["owner"].value.should eq "Bob"
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the values changed on the camera along with their choices" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          FakeDriver.settings["iso"] = FakeDriver::Setting.new(:radio, "800", %w[800 1600])
          camera.preserving_config(:iso) { camera.update(iso: 1600) }
          FakeDriver.settings["iso"].value.should eq "800"
        end
      end

      it "keeps the widgets returned previously in use" do
        with_configured_camera do |camera|
          iso = camera[:iso].as_radio
          camera.preserving_config do
            iso.value = "400"
            camera.save.should be_true
            FakeDriver.settings["iso"].value.should eq "400"
          end
          FakeDriver.settings["iso"].value.should eq "100"
          iso.value.should eq "100"
        end
      end

      it "keeps the widgets returned previously in use when they became read-only" do
        with_configured_camera do |camera|
          owner, iso = camera[:owner], camera[:iso]
          camera[:owner] = "Jane"
          camera[:iso] = "200"
          # i.e. a setting writable only in some of the camera modes
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Joe", readonly: true)
          camera.preserving_config { }
          camera[:owner].should be owner
          owner.readonly?.should be_true
          owner.value.should eq "Joe"
          owner.changed?.should be_false
          camera[:iso].should be iso
          iso.value.should eq "200"
          iso.changed?.should be_true

          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Joe")
          camera.reload
          camera[:owner].should be owner
          owner.readonly?.should be_false
          camera[:owner] = "Jane"
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the values changed before the block as unsaved ones" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          camera.preserving_config { camera.reload }
          FakeDriver.settings["owner"].value.should eq "John"
          camera[:owner].value.should eq "Jane"
          camera.dirty?.should be_true
        end
      end

      it "skips the values changed before the block no longer valid as dates" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          expect_raises(::Exception, "boom") do
            camera.preserving_config do
              # The setting changes its type (i.e. along with the camera mode)
              FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
              camera.reload
              raise "boom"
            end
          end
          camera[:owner].value.should eq Time.utc(2020, 1, 2, 3, 4, 5)
        end
      end

      it "restores the other values when some are no longer valid" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400, owner: "Jane")
            # The setting changes its type (i.e. along with the camera mode)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
            camera.reload
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:owner].value.should eq Time.utc(2020, 1, 2, 3, 4, 5)
          camera.dirty?.should be_false
        end
      end

      it "discards the unsaved values of the ones no longer valid" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            # The setting changes its type (i.e. along with the camera mode)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
            camera.reload
            camera[:owner] = Time.utc(2021, 1, 1)
          end
          FakeDriver.settings["iso"].value.should eq "100"
          # Neither restored (as a text), nor saved along with the restore
          FakeDriver.settings["owner"].value.should eq "2020-01-02T03:04:05Z"
          camera[:owner].value.should eq Time.utc(2020, 1, 2, 3, 4, 5)
          camera.dirty?.should be_false
        end
      end

      it "discards the unsaved values of the ones no longer valid when retrying the restore" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
            camera.reload
            camera[:owner] = Time.utc(2021, 1, 1)
            # The first attempt to restore fails, making it reload and retry
            FakeDriver.set_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "2020-01-02T03:04:05Z"
          camera[:owner].value.should eq Time.utc(2020, 1, 2, 3, 4, 5)
          camera.dirty?.should be_false
        end
      end

      it "restores the camera values of the ones saved within the block" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          camera.preserving_config do
            camera.update(iso: 400)
            FakeDriver.settings["owner"].value.should eq "Jane"
          end
          FakeDriver.settings["owner"].value.should eq "John"
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:owner].value.should eq "Jane"
          camera.dirty?.should be_true
        end
      end

      it "restores the values changed before the block when it raises" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          expect_raises(::Exception, "boom") do
            camera.preserving_config do
              camera.update(owner: "Bob")
              raise "boom"
            end
          end
          FakeDriver.settings["owner"].value.should eq "John"
          camera[:owner].value.should eq "Jane"
          camera.dirty?.should be_true
        end
      end

      it "restores the original values" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400, owner: "Jane")
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "John"
        end
      end

      it "restores only the given keys" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso) do
            camera.update(iso: 400, owner: "Jane")
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "returns the value of the block" do
        with_configured_camera do |camera|
          camera.preserving_config { 42 }.should eq 42
          camera.preserving_config(:iso) { camera[:iso].to_s }.should eq "100"
        end
      end

      it "raises on unknown keys" do
        with_configured_camera do |camera|
          called = false
          expect_raises(UnknownSettingError, "Unknown setting: nope") do
            camera.preserving_config(:iso, :nope) { called = true }
          end
          called.should be_false
        end
      end

      it "restores empty values" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "None", %w[None Auto])
          FakeDriver.settings["artist"] = FakeDriver::Setting.new(:text, "")
          camera.reload

          camera.preserving_config do
            camera.update(mode: "Auto", artist: "Jane")
          end
          FakeDriver.settings["mode"].value.should eq "None"
          FakeDriver.settings["artist"].value.should eq ""
        end
      end

      it "does not save unchanged values" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "None", %w[None Auto])
          camera.reload

          camera.preserving_config { }
          FakeDriver.calls[:set_config].should eq 0
        end
      end

      it "raises the original exception when restoring fails" do
        with_configured_camera do |camera|
          set_config_calls = 0
          expect_raises(::Exception, "oops") do
            camera.preserving_config do
              camera.update(iso: 400)
              FakeDriver.fail_set_config = true
              set_config_calls = FakeDriver.calls[:set_config]
              raise "oops"
            end
          end
          # The restore was attempted (and failed)
          FakeDriver.calls[:set_config].should be > set_config_calls
          FakeDriver.settings["iso"].value.should eq "400"
        end
      end

      it "raises when restoring fails" do
        with_configured_camera do |camera|
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: 400)
              FakeDriver.fail_set_config = true
            end
          end
        end
      end

      it "does not restore read-only values" do
        with_configured_camera do |camera|
          FakeDriver.settings["shots"] = FakeDriver::Setting.new(:text, "10", readonly: true)
          camera.reload

          camera.preserving_config do
            # simulate the camera updating the value on its own
            FakeDriver.settings["shots"] = FakeDriver::Setting.new(:text, "9", readonly: true)
            camera.reload
          end
          FakeDriver.calls[:set_config].should eq 0
        end
      end

      it "restores the original values changed back without saving" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            camera[:iso] = 100
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "doesn't restore the values of settings which became read-only" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(owner: "Jane")
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane", readonly: true)
            camera.reload
          end
          FakeDriver.settings["owner"].value.should eq "Jane"
          camera.dirty?.should be_false
        end
      end

      it "doesn't restore the values of settings which have no value anymore" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(owner: "Jane")
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:button)
            camera.reload
          end
          camera.dirty?.should be_false
        end
      end

      it "doesn't restore the values of settings which became read-only on the camera only" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(owner: "Jane")
            # Left unsaved, so the values on the camera are read (see `#dirty?`)
            camera[:iso] = 400
            # Not reloaded, so the setting is still writable locally
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane", readonly: true)
          end
          FakeDriver.settings["owner"].value.should eq "Jane"
          camera[:owner].value.should eq "Jane"
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the original values of settings that are still present" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            # i.e. a setting available only in some of the camera modes
            FakeDriver.settings.delete("owner")
            camera.reload
          end
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the original values when retrying after settings are gone" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400, owner: "Jane")
            # i.e. a setting available only in some of the camera modes
            FakeDriver.settings.delete("owner")
            # Make the first restore attempt fail, to have it retried
            FakeDriver.set_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "keeps the original values as unsaved changes when reading the configuration fails before restoring" do
        with_configured_camera do |camera|
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(owner: "Jane")
              camera[:owner] = "Unsaved"
              # i.e. the camera being busy
              FakeDriver.config_untouched = true
            end
          end
          FakeDriver.config_untouched = false
          FakeDriver.settings["owner"].value.should eq "Jane"
          camera.dirty?.should be_true
          camera[:owner].value.should eq "John"
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "John"
        end
      end

      it "discards the unsaved changes made within the block with the values reloaded meanwhile" do
        with_configured_camera do |camera|
          camera.preserving_config do
            # Changed on the camera itself
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "400")
            camera.reload(:iso).value.should eq "400"
            camera[:iso] = "200"
          end
          FakeDriver.settings["iso"].value.should eq "400"
          camera[:iso].value.should eq "400"
          camera.dirty?.should be_false
        end
      end

      it "reads the whole configuration once, rather than each of the many settings discarded" do
        with_configured_camera do |camera|
          FakeDriver.settings["artist"] = FakeDriver::Setting.new(:text, "John")
          FakeDriver.settings["copyright"] = FakeDriver::Setting.new(:text, "John")
          camera.reload
          full_reads = single_reads = 0
          camera.preserving_config do
            camera[:iso] = "200"
            camera[:owner] = "Jane"
            camera[:artist] = "Jane"
            camera[:copyright] = "Jane"
            # Changed on the camera itself
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "400")
            full_reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          (FakeDriver.calls[:get_config] - full_reads).should eq 1
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 0
          camera[:iso].value.should eq "400"
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "reads the whole configuration once, rather than each of the settings discarded, when reading the single ones isn't supported by the driver" do
        with_configured_camera do |camera|
          full_reads = single_reads = 0
          camera.preserving_config do
            camera[:iso] = "200"
            camera[:owner] = "Jane"
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "400")
            FakeDriver.single_config_failures = 100
            FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_NOT_SUPPORTED
            full_reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          (FakeDriver.calls[:get_config] - full_reads).should eq 1
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
          camera[:iso].value.should eq "400"
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "discards the many unsaved changes made within the block when reading the configuration fails" do
        with_configured_camera do |camera|
          FakeDriver.settings["artist"] = FakeDriver::Setting.new(:text, "John")
          FakeDriver.settings["copyright"] = FakeDriver::Setting.new(:text, "John")
          camera.reload
          camera.preserving_config do
            camera[:iso] = "200"
            camera[:owner] = "Jane"
            camera[:artist] = "Jane"
            camera[:copyright] = "Jane"
            FakeDriver.config_untouched = true
          end
          FakeDriver.config_untouched = false
          camera[:iso].value.should eq "100"
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "discards the unsaved changes made within the block when reading the values reverted fails" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera[:iso] = "200"
            # i.e. while the camera is busy
            FakeDriver.single_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "raises when reading the values which couldn't be reverted fails, while discarding the unsaved changes made within the block" do
        with_configured_camera do |camera|
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              # Appeared within the block, and so missing from the preserved values
              FakeDriver.settings["artist"] = FakeDriver::Setting.new(:text, "John")
              camera.reload
              camera[:artist] = "Jane"
              FakeDriver.single_config_failures = 1
            end
          end
          FakeDriver.settings["artist"].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "restores just the settings saved within the block when saving fails" do
        with_configured_camera do |camera|
          camera.preserving_config do
            # Stops saving the rest, with the ISO saved before
            FakeDriver.failing_setting = "owner"
            expect_raises(GPhoto2::Error) do
              camera.update(iso: "400", owner: "Jane")
            end
            FakeDriver.failing_setting = nil
            camera[:owner] = "John"
            # Changed on the camera itself, after the failed save
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(value: "Bob")
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "Bob"
          camera[:owner].value.should eq "Bob"
        end
      end

      it "restores the settings attempted to be saved within the block when saving fails, and these are missing from the values on the camera" do
        with_configured_camera do |camera|
          camera.preserving_config do
            # Stops saving the rest, with the ISO saved before
            FakeDriver.failing_setting = "owner"
            # Left out by the driver for a while, when telling which got saved
            iso = nil
            FakeDriver.before_get_config = -> : Nil {
              if left_out = iso
                FakeDriver.settings["iso"] = left_out
                FakeDriver.before_get_config = nil
              else
                iso = FakeDriver.settings.delete("iso")
              end
            }
            expect_raises(GPhoto2::Error) do
              camera.update(iso: "400", owner: "Jane")
            end
            FakeDriver.failing_setting = nil
            # The write outcome can't be told, so it's kept to be retried
            camera[:iso].changed?.should be_true
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "restores all of the settings attempted to be saved within the block when saving fails, and the values on the camera can't be told" do
        with_configured_camera do |camera|
          camera.preserving_config do
            FakeDriver.failing_setting = "owner"
            # Reading the values on the camera fails as well
            FakeDriver.config_untouched = true
            expect_raises(GPhoto2::Error) do
              camera.update(iso: "400", owner: "Jane")
            end
            FakeDriver.failing_setting = nil
            FakeDriver.config_untouched = false
            camera[:owner] = "Jane"
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(value: "Bob")
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "John"
        end
      end

      it "keeps the unsaved changes made before the block over the original values when restoring fails" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: "400")
              # Both the restore attempts fail
              FakeDriver.set_config_failures = 2
            end
          end
          FakeDriver.settings["iso"].value.should eq "400"
          camera[:iso].value.should eq "200"
          camera[:iso].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      it "does not retry restoring the original values when cancelled" do
        with_configured_camera do |camera|
          error = expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: 400)
              FakeDriver.set_config_failures = 1
              FakeDriver.set_config_error = LibGPhoto2::GP_ERROR_CANCEL
              FakeDriver.calls.clear
            end
          end
          error.result.should eq Result::CANCEL
          FakeDriver.calls[:set_config].should eq 1
          FakeDriver.settings["iso"].value.should eq "400"
        end
      end

      it "reports the cancellation while awaiting the settings of the unsaved changes made before the block" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          single_reads = 0
          error = expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              # i.e. a setting writable only in some of the camera modes
              FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
              camera.reload(:owner)
              FakeDriver.single_config_failures = 1
              FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_CANCEL
              single_reads = FakeDriver.calls[:get_single_config]
            end
          end
          error.result.should eq Result::CANCEL
          # Not awaited any longer
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
        end
      end

      it "doesn't await the settings of the unsaved changes made before the block when cancelled while restoring" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          single_reads = 0
          error = expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: "400")
              # i.e. a setting writable only in some of the camera modes
              FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
              FakeDriver.single_config_failures = 1
              FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_CANCEL
              single_reads = FakeDriver.calls[:get_single_config]
            end
          end
          error.result.should eq Result::CANCEL
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
        end
      end

      it "doesn't let the cancellation while awaiting the settings of the unsaved changes made before the block mask the failed restore" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          error = expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: 400)
              FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
              camera.reload(:owner)
              # Both the restore attempts fail
              FakeDriver.set_config_failures = 2
              FakeDriver.single_config_failures = 1
              FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_CANCEL
            end
          end
          error.result.should eq Result::IO
          FakeDriver.single_config_failures.should eq 0
        end
      end

      it "doesn't save the unrelated unsaved changes" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso) do
            camera.update(iso: 400)
            camera[:owner] = "Jane"
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should_not eq "Jane"
          # Still pending, to be saved explicitly
          camera.dirty?.should be_true
          camera[:owner].value.should eq "Jane"
          camera.save
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "keeps the unrelated unsaved changes when retrying the restore" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso) do
            camera.update(iso: 400)
            camera[:owner] = "Jane"
            # Make the first restore attempt fail, to have it retried
            FakeDriver.set_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should_not eq "Jane"
          camera.dirty?.should be_true
          camera[:owner].value.should eq "Jane"
          camera.save
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "skips the unrelated unsaved changes no longer valid after retrying the restore" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso) do
            camera.update(iso: 400)
            camera[:owner] = "Jane"
            camera[:flash] = true
            # The setting changes its type (i.e. along with the camera mode)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:toggle, "0")
            # Make the first restore attempt fail, to have it retried
            FakeDriver.set_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:owner].value.should eq 0
          camera[:flash].value.should eq 1
          camera.dirty?.should be_true
        end
      end

      it "skips the unrelated unsaved changes which became read-only after retrying the restore" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso) do
            camera.update(iso: 400)
            camera[:owner] = "Jane"
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John", readonly: true)
            # Make the first restore attempt fail, to have it retried
            FakeDriver.set_config_failures = 1
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "restores the original values when leaving the block with break" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            break
          end
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "leaves the settings not touched by the block alone" do
        with_configured_camera do |camera|
          # i.e. the camera clock, exposed by the PTP driver as a text as well
          FakeDriver.settings["5011"] = FakeDriver::Setting.new(:text, "20200101T000000")
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-01T00:00:00Z")
          camera[:owner] = "Jane"
          camera.preserving_config do
            camera.update(iso: 400)
            FakeDriver.settings["5011"] = FakeDriver::Setting.new(:text, "20200101T000500")
            FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-01T00:05:00Z")
            camera.reload
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["5011"].value.should eq "20200101T000500"
          FakeDriver.settings["datetime"].value.should eq "2020-01-01T00:05:00Z"
        end
      end

      it "doesn't fail on the settings changed and refused by the camera" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Bob")
            FakeDriver.failing_setting = "owner"
            :ok
          end.should eq :ok
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the given keys changed by the camera itself" do
        with_configured_camera do |camera|
          camera.preserving_config(:owner) do
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Bob")
          end
          FakeDriver.settings["owner"].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "restores the settings writable only after restoring the others" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          FakeDriver.settings["aperture"] = FakeDriver::Setting.new(:text, "4")
          # The aperture is writable in the manual mode only
          FakeDriver.after_set_config = -> : Nil {
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(
              readonly: FakeDriver.settings["mode"].value != "M")
          }
          camera.preserving_config do
            camera.update(aperture: "8")
            camera.update(mode: "P")
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["aperture"].value.should eq "4"
          camera[:aperture].value.should eq "4"
          camera.dirty?.should be_false
        end
      end

      it "restores the date changed before the block and saved within it" do
        with_configured_camera do |camera|
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-01T00:00:00Z")
          camera[:datetime] = Time.utc(2021, 1, 1)
          camera.preserving_config { camera.update(iso: 400) }
          FakeDriver.settings["datetime"].value.should eq "2020-01-01T00:00:00Z"
          camera[:datetime].value.should eq Time.utc(2021, 1, 1)
          camera.dirty?.should be_true
        end
      end

      it "leaves the unsaved changes made before the block alone" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          camera.preserving_config { }
          FakeDriver.calls[:set_config].should eq 0
          FakeDriver.calls[:get_config].should eq 2
          camera[:owner].value.should eq "Jane"
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "restores the values saved within the nested blocks" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.preserving_config(:owner) { camera.update(iso: 400, owner: "Jane") }
            FakeDriver.settings["iso"].value.should eq "400"
            FakeDriver.settings["owner"].value.should eq "John"
          end
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "restores the values saved before the save failed" do
        with_configured_camera do |camera|
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              FakeDriver.failing_setting = "owner"
              begin
                camera.update(iso: 400, owner: "Jane")
              ensure
                FakeDriver.settings["iso"].value.should eq "400"
                FakeDriver.failing_setting = nil
              end
            end
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "John"
        end
      end

      it "discards the changes left unsaved, without saving" do
        with_configured_camera do |camera|
          FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-01T00:00:00Z")
          camera.preserving_config do
            camera[:iso] = 100
            camera[:owner] = "Jane"
            camera[:datetime] = Time.utc(2021, 1, 1)
            FakeDriver.settings["datetime"] = FakeDriver::Setting.new(:date, "2020-01-01T00:05:00Z")
          end
          camera.dirty?.should be_false
          camera[:owner].value.should eq "John"
          FakeDriver.settings["datetime"].value.should eq "2020-01-01T00:05:00Z"
          FakeDriver.calls[:set_config].should eq 0
          FakeDriver.calls[:get_config].should eq 1
        end
      end

      it "awaits the settings reported as read-only by the driver cache" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          camera.preserving_config do
            camera.update(owner: "Jane", mode: "P")
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane", readonly: true)

            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              # Writable again, but noticed only after a couple of reads
              if FakeDriver.settings["mode"].value == "M" && (reads += 1) == 3
                FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane")
              end
            }
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["owner"].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "doesn't await the settings of the unsaved changes made before the block, given up when restoring" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          single_reads = 0
          camera.preserving_config do
            camera.update(iso: "400")
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
            single_reads = FakeDriver.calls[:get_single_config]
          end
          FakeDriver.settings["iso"].value.should eq "400"
          # Awaited once, for all of the attempts (see `AWAIT_ATTEMPTS`)
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 6
        end
      end

      it "awaits the settings of the unsaved changes made before the block, writable again after retrying the restore" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          camera[:iso] = "200"
          camera.preserving_config do
            camera.update(iso: "400", mode: "P")
            # Reported as read-only by the driver cache for a while
            FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: true)
            # i.e. a setting writable only in the manual mode
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)

            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              if (reads += 1) == 3
                FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: false)
              end
            }
            FakeDriver.after_set_config = -> : Nil {
              if FakeDriver.settings["mode"].value == "M"
                FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
              end
            }
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:iso].value.should eq "200"
          camera[:iso].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "200"
        end
      end

      {
        "not supported by the driver" => -> : Nil {
          FakeDriver.single_config_failures = 100
          FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_NOT_SUPPORTED
        },
        "failing to tell their values" => -> : Nil {
          FakeDriver.single_config_untouched = true
        },
      }.each do |description, setup|
        it "awaits the settings by reading the whole configuration, with the single ones #{description}" do
          with_configured_camera do |camera|
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            full_reads = 0
            camera.preserving_config do
              camera.update(iso: "400", mode: "P")
              # i.e. a setting writable only in the manual mode
              FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
              FakeDriver.after_set_config = -> : Nil {
                if FakeDriver.settings["mode"].value == "M"
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
                end
              }
              setup.call
              full_reads = FakeDriver.calls[:get_config]
            end
            FakeDriver.settings["mode"].value.should eq "M"
            FakeDriver.settings["iso"].value.should eq "100"
            camera[:iso].value.should eq "100"
            camera.dirty?.should be_false
            # Restoring the mode, awaiting the ISO, restoring it, and
            # comparing the mode once again
            (FakeDriver.calls[:get_config] - full_reads).should eq 4
          end
        end
      end

      [nil, %w[iso mode]].each do |keys|
        it "restores the settings changed by the camera along with restoring the others#{" of the given keys" if keys}" do
          with_configured_camera do |camera|
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.preserving_config(keys) do
              # Saved and changed back, matching the original value then
              camera.update(iso: "400", mode: "P")
              camera.update(iso: "100")

              FakeDriver.after_set_config = -> : Nil {
                # i.e. the camera adjusting the ISO along with its mode
                if FakeDriver.settings["mode"].value == "M"
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
                  FakeDriver.after_set_config = nil
                end
              }
            end
            FakeDriver.settings["mode"].value.should eq "M"
            FakeDriver.settings["iso"].value.should eq "100"
            camera[:iso].value.should eq "100"
            camera.dirty?.should be_false
          end
        end

        it "restores the settings changed by the camera along with restoring them all at once#{" of the given keys" if keys}" do
          with_configured_camera do |camera|
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.preserving_config(keys) do
              camera.update(iso: "400", mode: "P")

              FakeDriver.after_set_config = -> : Nil {
                # i.e. the camera adjusting the ISO along with its mode,
                # once both are restored
                if FakeDriver.settings["mode"].value == "M"
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(value: "200")
                  FakeDriver.after_set_config = nil
                end
              }
            end
            FakeDriver.settings["mode"].value.should eq "M"
            FakeDriver.settings["iso"].value.should eq "100"
            camera[:iso].value.should eq "100"
            camera.dirty?.should be_false
          end
        end

        it "awaits the settings becoming read-only while retrying a failed save of the restored values#{" of the given keys" if keys}" do
          with_configured_camera do |camera|
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.preserving_config(keys) do
              camera.update(iso: "400", mode: "P")

              FakeDriver.set_config_failures = 1
              reads = 0
              FakeDriver.before_get_config = -> : Nil {
                # Once the save of the restored values fails, i.e. a setting
                # writable only in the manual mode, read-only in the current one
                if (reads += 1) == 2
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
                end
              }
              FakeDriver.after_set_config = -> : Nil {
                if FakeDriver.settings["mode"].value == "M"
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
                end
              }
            end
            FakeDriver.settings["mode"].value.should eq "M"
            FakeDriver.settings["iso"].value.should eq "100"
            camera[:iso].value.should eq "100"
            camera.dirty?.should be_false
          end
        end

        it "restores the settings writable again after retrying the restore#{" of the given keys" if keys}" do
          with_configured_camera do |camera|
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.preserving_config(keys) do
              camera.update(iso: "400", mode: "P")
              # Reported as read-only by the driver cache for a while
              FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: true)
              # i.e. a setting writable only in the manual mode
              FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)

              reads = 0
              FakeDriver.before_get_config = -> : Nil {
                if (reads += 1) == 3
                  FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: false)
                end
              }
              FakeDriver.after_set_config = -> : Nil {
                if FakeDriver.settings["mode"].value == "M"
                  FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
                end
              }
            end
            FakeDriver.settings["mode"].value.should eq "M"
            FakeDriver.settings["iso"].value.should eq "100"
            camera[:iso].value.should eq "100"
            camera[:iso].writable?.should be_true
            camera.dirty?.should be_false
          end
        end
      end

      it "retries the restore a bounded number of times, when the settings keep being reported differently" do
        with_configured_camera do |camera|
          reads = single_reads = 0
          camera.preserving_config do
            camera.update(iso: "400")
            # Read-only when reading the whole configuration, but writable
            # when reading the single setting, every time
            readonly = false
            FakeDriver.before_get_config = -> : Nil {
              readonly = !readonly
              FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: readonly)
            }
            reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          FakeDriver.settings["iso"].value.should eq "400"
          # Once per each of the settings to restore (just the ISO), and once more
          (FakeDriver.calls[:get_config] - reads).should eq 2
          # Awaited before retrying only, not once out of the retries
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
        end
      end

      it "awaits the settings for the same time at most since the last one restored, through all of the restore" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          camera[:iso] = "200"
          single_reads = 0
          camera.preserving_config do
            camera.update(iso: "400", mode: "P")
            # Reported as read-only by the driver cache for a while
            FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: true)
            # i.e. a setting writable only in some other mode
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)

            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              if (reads += 1) == 3
                FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(readonly: false)
              end
            }
            single_reads = FakeDriver.calls[:get_single_config]
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["iso"].value.should eq "400"
          # Both checked until the mode is found writable, then the ISO once
          # per each of the attempts (see `AWAIT_ATTEMPTS`) after restoring it,
          # and not anymore when setting the unsaved changes once again
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 2 + 6
        end
      end

      it "doesn't renew the time to await the settings for, when restoring the others saves nothing" do
        with_configured_camera do |camera|
          single_reads = 0
          camera.preserving_config do
            camera.update(iso: "400", owner: "Jane")
            # The setting changes its type (i.e. along with the camera mode),
            # so that its original value can't be restored anymore
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")

            # Writable just on every 6th check of the single setting, but
            # read-only when reading the whole configuration, every time
            checks = 0
            last_single_reads = FakeDriver.calls[:get_single_config]
            FakeDriver.before_get_config = -> : Nil {
              single = FakeDriver.calls[:get_single_config] != last_single_reads
              last_single_reads = FakeDriver.calls[:get_single_config]
              writable = single && (checks += 1) % 6 == 0
              FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: !writable)
            }
            single_reads = FakeDriver.calls[:get_single_config]
          end
          FakeDriver.settings["iso"].value.should eq "400"
          # Checked once per each of the attempts (see `AWAIT_ATTEMPTS`), and
          # once more after retrying the restore, with no time left to await
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 6 + 1
        end
      end

      {3 => {0, 3 * 6}, 4 => {6, 0}}.each do |count, (awaiting_full_reads, awaiting_single_reads)|
        it "awaits #{count} settings by reading #{count > 3 ? "the whole configuration" : "each of them"}" do
          with_configured_camera do |camera|
            keys = Array.new(count) { |i| "setting#{i}" }
            keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
            camera.reload
            full_reads = single_reads = 0
            camera.preserving_config do
              keys.each { |key| camera[key] = "b" }
              camera.save
              # i.e. settings writable only in some other camera mode
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
              full_reads = FakeDriver.calls[:get_config]
              single_reads = FakeDriver.calls[:get_single_config]
            end
            # Reading the configuration to restore these, and then awaiting
            # these once per each of the attempts (see `AWAIT_ATTEMPTS`)
            (FakeDriver.calls[:get_config] - full_reads).should eq 1 + awaiting_full_reads
            (FakeDriver.calls[:get_single_config] - single_reads).should eq awaiting_single_reads
          end
        end
      end

      it "doesn't check the settings found writable again, while awaiting the others" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          single_reads = 0
          camera.preserving_config do
            camera.update(iso: "400", owner: "Jane", mode: "P")
            # i.e. the settings writable only in the manual mode
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)

            reads = 0
            FakeDriver.after_set_config = -> : Nil {
              if FakeDriver.settings["mode"].value == "M"
                FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
                reads = 0
              end
            }
            FakeDriver.before_get_config = -> : Nil {
              # Writable again, but noticed only after a couple of reads
              if FakeDriver.settings["mode"].value == "M" && (reads += 1) == 3
                FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: false)
              end
            }
            single_reads = FakeDriver.calls[:get_single_config]
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.settings["owner"].value.should eq "John"
          # The ISO once (restored right away), then just the owner
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 4
        end
      end

      it "doesn't await the read-only settings with the original values" do
        with_configured_camera do |camera|
          camera.preserving_config(:iso, :owner) do
            camera.update(iso: 400)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "John", readonly: true)
          end
          FakeDriver.settings["iso"].value.should eq "100"
          FakeDriver.calls[:get_single_config].should eq 0
        end
      end

      it "awaits the only setting to restore, when missing at first" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)

            # Drivers skip the settings failed to be read (i.e. while being busy)
            iso = FakeDriver.settings.delete("iso").not_nil!
            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              FakeDriver.settings["iso"] = iso if (reads += 1) == 3
            }
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "awaits the only setting to restore, when read-only at first" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)

            iso = FakeDriver.settings["iso"]
            FakeDriver.settings["iso"] = iso.copy_with(readonly: true)
            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              FakeDriver.settings["iso"] = iso if (reads += 1) == 3
            }
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "doesn't repeat the actions always reported as changed" do
        with_configured_camera do |camera|
          # Reported as `2` regardless of its state (like by the PTP driver)
          FakeDriver.settings["movie"] = FakeDriver::Setting.new(:toggle, "2")
          saved = [] of String
          FakeDriver.after_set_config = -> : Nil {
            saved << FakeDriver.settings["movie"].value
            FakeDriver.settings["movie"] = FakeDriver::Setting.new(:toggle, "2")
          }
          camera.preserving_config do
            camera.update(movie: true)
            camera.update(movie: false)
          end
          saved.should eq %w[1 0]
        end
      end

      it "awaits the settings while the camera is busy" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400)

            iso = FakeDriver.settings["iso"]
            FakeDriver.settings["iso"] = iso.copy_with(readonly: true)
            FakeDriver.single_config_failures = 2
            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              FakeDriver.settings["iso"] = iso if (reads += 1) == 4
            }
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera.dirty?.should be_false
        end
      end

      it "awaits the settings missing at first, which were empty" do
        with_configured_camera do |camera|
          FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "")
          camera.preserving_config do
            camera.update(owner: "Jane")

            owner = FakeDriver.settings.delete("owner").not_nil!
            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              FakeDriver.settings["owner"] = owner if (reads += 1) == 3
            }
          end
          FakeDriver.settings["owner"].value.should eq ""
          camera[:owner].raw_value.should eq ""
        end
      end

      it "discards the changes left unsaved of the given settings, read-only before the block" do
        with_configured_camera do |camera|
          FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
          camera.preserving_config(:owner) do
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: false)
            camera.reload
            camera[:owner] = "Jane"
          end
          camera.dirty?.should be_false
          camera[:owner].value.should eq "John"
          FakeDriver.calls[:set_config].should eq 0
        end
      end

      it "discards the changes left unsaved of the settings appeared within the block" do
        with_configured_camera do |camera|
          camera.preserving_config do
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.reload
            camera[:mode] = "P"
          end
          camera.dirty?.should be_false
          camera[:mode].value.should eq "M"
          FakeDriver.calls[:set_config].should eq 0
        end
      end

      it "reads the configuration once, discarding the changes left unsaved of the settings appeared within the block before restoring the others" do
        with_configured_camera do |camera|
          reads = 0
          camera.preserving_config do
            camera.update(iso: "400")
            FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
            camera.reload
            camera[:mode] = "P"
            reads = FakeDriver.calls[:get_config]
          end
          (FakeDriver.calls[:get_config] - reads).should eq 1
          FakeDriver.settings["iso"].value.should eq "100"
          camera.dirty?.should be_false
          camera[:mode].value.should eq "M"
        end
      end

      it "restores the unsaved changes made before the block to the settings writable again after restoring the others" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          FakeDriver.settings["aperture"] = FakeDriver::Setting.new(:radio, "4", %w[4 8])
          FakeDriver.after_set_config = -> : Nil {
            # Writable only in the manual mode
            readonly = FakeDriver.settings["mode"].value != "M"
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(readonly: readonly)
          }
          camera[:aperture] = "8"
          camera.preserving_config do
            camera.update(aperture: "4", mode: "P")
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["aperture"].value.should eq "4"
          camera[:aperture].value.should eq "8"
          camera[:aperture].changed?.should be_true
        end
      end

      it "restores the unsaved changes made before the block to the settings writable again at different times" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          camera[:owner] = "Jane"
          full_reads = 0
          camera.preserving_config do
            # i.e. settings writable only in some of the camera modes
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
            camera.reload

            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              case reads += 1
              when 1
                FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
              when 4
                FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: false)
              end
            }
            full_reads = FakeDriver.calls[:get_config]
          end
          # Just the settings found writable are reloaded
          (FakeDriver.calls[:get_config] - full_reads).should eq 0
          camera[:iso].changed?.should be_true
          camera[:owner].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "200"
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "awaits the settings of the unsaved changes made before the block, besides the ones writable with values no longer valid" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          camera[:owner] = "Jane"
          full_reads = single_reads = 0
          camera.preserving_config do
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
            # The setting changes its type (i.e. along with the camera mode)
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:date, "2020-01-02T03:04:05Z")
            camera.reload

            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              if (reads += 1) == 4
                FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
              end
            }
            full_reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          camera[:iso].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "200"
          # Both checked once, the ISO once more after awaiting, each reloaded
          # along with being found writable, and not read anymore after that
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 4
          (FakeDriver.calls[:get_config] - full_reads).should eq 0
        end
      end

      {3 => {0, 3}, 8 => {2, 0}}.each do |count, (expected_full_reads, expected_single_reads)|
        it "restores #{count} of the unsaved changes made before the block, becoming writable at once, by reading #{count > 3 ? "the whole configuration" : "each of them"}" do
          with_configured_camera do |camera|
            keys = Array.new(count) { |i| "setting#{i}" }
            keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
            camera.reload
            keys.each { |key| camera[key] = "b" }
            full_reads = single_reads = 0
            camera.preserving_config do
              # i.e. settings writable only in some other camera mode
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
              camera.reload

              FakeDriver.before_get_config = -> : Nil {
                # Writable again before the first of the checks
                keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
                FakeDriver.before_get_config = nil
              }
              full_reads = FakeDriver.calls[:get_config]
              single_reads = FakeDriver.calls[:get_single_config]
            end
            keys.each { |key| camera[key].changed?.should be_true }
            camera.save.should be_true
            keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
            # Checked and reloaded one by one, or else read at once,
            # to be checked and then reloaded
            (FakeDriver.calls[:get_config] - full_reads).should eq expected_full_reads
            (FakeDriver.calls[:get_single_config] - single_reads).should eq expected_single_reads
          end
        end
      end

      {3, 4}.each do |count|
        it "keeps the unsaved changes made before the block set already, read-only while #{count} of the others becoming writable at once are reloaded" do
          with_configured_camera do |camera|
            keys = Array.new(count) { |i| "setting#{i}" }
            keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
            camera.reload
            camera[:owner] = "Jane"
            keys.each { |key| camera[key] = "b" }
            camera.preserving_config do
              # i.e. settings writable only in some other camera mode
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
              camera.reload

              start = seen = FakeDriver.calls[:get_config]
              FakeDriver.before_get_config = -> : Nil {
                keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
                # Read-only just while reading the whole configuration
                # once again, after awaiting the others that way
                full_reads = FakeDriver.calls[:get_config]
                readonly = full_reads - start == 2 && full_reads != seen
                seen = full_reads
                FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: readonly)
              }
            end
            camera[:owner].changed?.should be_true
            keys.each { |key| camera[key].changed?.should be_true }
            camera.save.should be_true
            FakeDriver.settings["owner"].value.should eq "Jane"
            keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
          end
        end
      end

      it "keeps the unsaved changes made before the block set already, read-only while reloading the whole configuration in place of one of the settings" do
        with_configured_camera do |camera|
          FakeDriver.settings["setting"] = FakeDriver::Setting.new(:text, "a")
          camera.reload
          camera[:owner] = "Jane"
          camera[:setting] = "b"
          camera.preserving_config do
            FakeDriver.settings["setting"] = FakeDriver.settings["setting"].copy_with(readonly: true)
            camera.reload

            start = seen = FakeDriver.calls[:get_config]
            FakeDriver.before_get_config = -> : Nil {
              # More than its value and read-only flag changes, which takes
              # reading the whole configuration to reload it (see `#reload`)
              FakeDriver.settings["setting"] = FakeDriver::Setting.new(:text, "a", label: "Setting")
              # Read-only just while reading the whole configuration
              full_reads = FakeDriver.calls[:get_config]
              readonly = full_reads - start == 1 && full_reads != seen
              seen = full_reads
              FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: readonly)
            }
          end
          camera[:owner].changed?.should be_true
          camera[:setting].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          FakeDriver.settings["setting"].value.should eq "b"
        end
      end

      it "keeps the unsaved changes made before the block set in an earlier round, read-only while the others are reloaded" do
        with_configured_camera do |camera|
          keys = Array.new(4) { |i| "setting#{i}" }
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          camera[:owner] = "Jane"
          keys.each { |key| camera[key] = "b" }
          camera.preserving_config do
            (keys + ["owner"]).each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
            camera.reload

            start = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config]
            FakeDriver.before_get_config = -> : Nil {
              reads = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config] - start
              # The owner becomes writable first, and is set, then the others
              # once checked again, and the owner is read-only once more
              # while these are reloaded
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: reads < 3) }
              FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: reads == 4)
            }
          end
          camera[:owner].changed?.should be_true
          keys.each { |key| camera[key].changed?.should be_true }
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
        end
      end

      it "keeps the unsaved changes made before the block set already, read-only while each of the rounds of the others is reloaded" do
        with_configured_camera do |camera|
          first = Array.new(4) { |i| "first#{i}" }
          second = Array.new(4) { |i| "second#{i}" }
          keys = first + second + ["last"]
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          camera[:owner] = "Jane"
          keys.each { |key| camera[key] = "b" }
          camera.preserving_config do
            keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
            camera.reload

            start = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config]
            FakeDriver.before_get_config = -> : Nil {
              reads = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config] - start
              # Each of the rounds becomes writable at once, and the owner is
              # read-only while these are reloaded, being set again in between
              writable = {first => 1, second => 5, ["last"] => 10}
              writable.each do |round, since|
                round.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: reads < since) }
              end
              FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: reads.in?(2, 6))
            }
          end
          camera[:owner].changed?.should be_true
          keys.each { |key| camera[key].changed?.should be_true }
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
          keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
        end
      end

      it "restores the unsaved changes made before the block of many of the settings becoming writable at once by reading each of them, when reading the whole configuration fails" do
        with_configured_camera do |camera|
          keys = Array.new(4) { |i| "setting#{i}" }
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          keys.each { |key| camera[key] = "b" }
          camera.preserving_config do
            keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
            camera.reload

            start = seen = FakeDriver.calls[:get_config]
            FakeDriver.before_get_config = -> : Nil {
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
              # Fails to read the whole configuration once these are found
              # writable that way, while reading each of them still works
              full_reads = FakeDriver.calls[:get_config]
              FakeDriver.config_untouched = full_reads - start == 2 && full_reads != seen
              seen = full_reads
            }
          end
          keys.each { |key| camera[key].changed?.should be_true }
          camera.save.should be_true
          keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
        end
      end

      {2, 4}.each do |failed|
        it "restores the unsaved changes made before the block of the other settings becoming writable at once, when reading the whole configuration fails, and so does reading the setting #{failed} of them" do
          with_configured_camera do |camera|
            keys = Array.new(4) { |i| "setting#{i}" }
            keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
            camera.reload
            keys.each { |key| camera[key] = "b" }
            camera.preserving_config do
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
              camera.reload

              start = seen = FakeDriver.calls[:get_config]
              single_reads = nil
              FakeDriver.before_get_config = -> : Nil {
                keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
                full_reads = FakeDriver.calls[:get_config]
                full = full_reads != seen
                seen = full_reads
                FakeDriver.config_untouched = full && full_reads - start == 2
                if FakeDriver.config_untouched?
                  single_reads = FakeDriver.calls[:get_single_config]
                elsif !full && (since = single_reads)
                  # Fails to read just one of them, each read after that
                  if FakeDriver.calls[:get_single_config] - since == failed
                    FakeDriver.single_config_failures = 1
                    FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_IO
                  end
                end
              }
            end
            keys.each_with_index do |key, i|
              camera[key].changed?.should eq(i + 1 != failed)
            end
            camera.save.should be_true
            keys.each_with_index do |key, i|
              FakeDriver.settings[key].value.should eq(i + 1 == failed ? "a" : "b")
            end
          end
        end
      end

      it "reports the cancellation while reading each of the settings of the unsaved changes made before the block, when reading the whole configuration fails" do
        with_configured_camera do |camera|
          keys = Array.new(4) { |i| "setting#{i}" }
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          keys.each { |key| camera[key] = "b" }
          single_reads = 0
          error = expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
              camera.reload

              start = seen = FakeDriver.calls[:get_config]
              FakeDriver.before_get_config = -> : Nil {
                keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
                full_reads = FakeDriver.calls[:get_config]
                FakeDriver.config_untouched = full_reads - start == 2 && full_reads != seen
                seen = full_reads
                if FakeDriver.config_untouched?
                  single_reads = FakeDriver.calls[:get_single_config]
                  FakeDriver.single_config_failures = 1
                  FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_CANCEL
                end
              }
            end
          end
          error.result.should eq Result::CANCEL
          # None of the others read any longer
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
        end
      end

      it "restores the unsaved changes made before the block of the settings becoming writable, when reading one of them found writable fails" do
        with_configured_camera do |camera|
          keys = %w[first second]
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          keys.each { |key| camera[key] = "b" }
          camera.preserving_config do
            keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
            camera.reload

            # Found writable by reading the whole configuration, and so
            # reloaded afterwards, rather than along with reading each of them
            FakeDriver.single_config_untouched = true
            start = FakeDriver.calls[:get_config]
            failed = false
            FakeDriver.before_get_config = -> : Nil {
              keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: false) }
              # Fails to read the first one once these are found writable,
              # while the second one takes reading the whole configuration
              if !failed && FakeDriver.calls[:get_config] - start == 1
                failed = true
                FakeDriver.single_config_failures = 1
                FakeDriver.single_config_error = LibGPhoto2::GP_ERROR_IO
              end
            }
          end
          keys.each { |key| camera[key].changed?.should be_true }
          camera.save.should be_true
          keys.each { |key| FakeDriver.settings[key].value.should eq "b" }
        end
      end

      it "restores the unsaved changes made before the block of the setting becoming writable by reading the whole configuration, without reading it once again, when more than its value and read-only flag have changed" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          full_reads = single_reads = 0
          camera.preserving_config do
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
            camera.reload

            # Takes reading the whole configuration to reload it
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: false, label: "Owner")
            full_reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          camera[:owner].changed?.should be_true
          camera[:owner].label.should eq "Owner"
          # Found writable, but not reloaded that way
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 1
          (FakeDriver.calls[:get_config] - full_reads).should eq 1
        end
      end

      it "restores the unsaved changes made before the block of the other settings becoming writable, when reading the whole configuration in place of the one found writable fails" do
        with_configured_camera do |camera|
          keys = %w[first second]
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          keys.each { |key| camera[key] = "b" }
          camera.preserving_config do
            keys.each { |key| FakeDriver.settings[key] = FakeDriver.settings[key].copy_with(readonly: true) }
            camera.reload

            seen = FakeDriver.calls[:get_config]
            failed = false
            FakeDriver.before_get_config = -> : Nil {
              # Takes reading the whole configuration to reload the first one
              FakeDriver.settings["first"] = FakeDriver.settings["first"].copy_with(readonly: false, label: "First")
              FakeDriver.settings["second"] = FakeDriver.settings["second"].copy_with(readonly: false)
              # Fails to read the whole configuration once
              full_reads = FakeDriver.calls[:get_config]
              full = full_reads != seen
              seen = full_reads
              FakeDriver.config_untouched = full && !failed
              failed ||= full
            }
          end
          camera["first"].changed?.should be_false
          camera["second"].changed?.should be_true
          camera.save.should be_true
          FakeDriver.settings["second"].value.should eq "b"
        end
      end

      it "doesn't keep awaiting the settings of the unsaved changes made before the block lost over and over" do
        with_configured_camera do |camera|
          keys = %w[first second third]
          keys.each { |key| FakeDriver.settings[key] = FakeDriver::Setting.new(:text, "a") }
          camera.reload
          keys.each { |key| camera[key] = "b" }
          reads = 0
          camera.preserving_config do
            FakeDriver.settings["third"] = FakeDriver.settings["third"].copy_with(readonly: true)
            camera.reload

            start = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config]
            seen = FakeDriver.calls[:get_config]
            FakeDriver.before_get_config = -> : Nil {
              reads = FakeDriver.calls[:get_config] + FakeDriver.calls[:get_single_config] - start
              full_reads = FakeDriver.calls[:get_config]
              full = full_reads != seen
              seen = full_reads
              keys.each_with_index do |key, i|
                # The first two are read-only by turns, each time the whole
                # configuration is read, which reloading any of these takes,
                # changing more than their values (see `#reload`), and so
                # both are lost by turns (unless it'd never end)
                readonly = i < 2 && reads < 100 && full && full_reads.odd? == i.zero?
                FakeDriver.settings[key] = FakeDriver::Setting.new(:text, FakeDriver.settings[key].value, readonly: readonly, label: "#{key} #{reads}")
              end
            }
          end
          reads.should be < 20
          camera[:third].changed?.should be_true
        end
      end

      it "skips the settings of the unsaved changes made before the block gone once found writable" do
        with_configured_camera do |camera|
          camera[:iso] = "200"
          camera[:owner] = "Jane"
          camera.preserving_config do
            # i.e. settings writable only in some of the camera modes
            FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: true)
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
            camera.reload

            # Found writable by reading the whole configuration, and so
            # reloaded afterwards, rather than along with reading each of them
            FakeDriver.single_config_untouched = true
            reads = 0
            FakeDriver.before_get_config = -> : Nil {
              case reads += 1
              when 1
                FakeDriver.settings["iso"] = FakeDriver.settings["iso"].copy_with(readonly: false)
                FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: false)
              when 4
                # Gone right before being reloaded
                FakeDriver.settings.delete("iso")
              end
            }
          end
          camera[:iso]?.should be_nil
          camera[:owner].value.should eq "Jane"
          camera[:owner].changed?.should be_true
        end
      end

      it "awaits the settings of the unsaved changes made before the block a bounded number of times, when these keep being reported writable, but not once reloaded" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          reads = single_reads = 0
          camera.preserving_config do
            # i.e. a setting writable only in some of the camera modes
            FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: true)
            camera.reload

            # Found writable by reading the whole configuration (rather than
            # along with reading it on its own), but read-only once reloaded
            # that way, every time
            FakeDriver.single_config_untouched = true
            readonly = true
            seen = FakeDriver.calls[:get_config]
            FakeDriver.before_get_config = -> : Nil {
              if FakeDriver.calls[:get_config] != seen
                seen = FakeDriver.calls[:get_config]
                readonly = !readonly
                FakeDriver.settings["owner"] = FakeDriver.settings["owner"].copy_with(readonly: readonly)
              end
            }
            reads = FakeDriver.calls[:get_config]
            single_reads = FakeDriver.calls[:get_single_config]
          end
          # Awaited, and reloaded once per each of the settings awaited
          # (just the owner), both taking reading the whole configuration
          (FakeDriver.calls[:get_single_config] - single_reads).should eq 2
          (FakeDriver.calls[:get_config] - reads).should eq 2
          camera[:owner].changed?.should be_false
        end
      end

      it "keeps the unsaved changes made before the block when the connection is closed within it" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          camera.preserving_config do
            camera.exit
            camera.dirty?.should be_false
            # The stubs are gone along with the driver
            FakeDriver.install(camera)
          end
          camera[:owner].value.should eq "Jane"
          camera.save.should be_true
          FakeDriver.settings["owner"].value.should eq "Jane"
        end
      end

      it "keeps the unrelated unsaved changes of the settings writable again after restoring the given keys" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          FakeDriver.settings["aperture"] = FakeDriver::Setting.new(:radio, "4", %w[4 8])
          FakeDriver.after_set_config = -> : Nil {
            # Writable only in the manual mode
            readonly = FakeDriver.settings["mode"].value != "M"
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(readonly: readonly)
          }
          camera[:aperture] = "8"
          camera.preserving_config(:mode) do
            # Changed on the camera itself (i.e. using its dial)
            FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(value: "P")
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(readonly: true)
            camera[:owner] = "Jane"
          end
          FakeDriver.settings["mode"].value.should eq "M"
          FakeDriver.settings["aperture"].value.should eq "4"
          camera[:aperture].value.should eq "8"
          camera[:aperture].changed?.should be_true
          camera[:owner].value.should eq "Jane"
          camera[:owner].changed?.should be_true
        end
      end

      it "drops the unsaved changes of the settings not given when the connection is closed within the block" do
        with_configured_camera do |camera|
          camera[:owner] = "Jane"
          camera.preserving_config(:iso) do
            camera.exit
            FakeDriver.install(camera)
          end
          camera[:owner].value.should eq "John"
          camera.dirty?.should be_false
        end
      end

      it "keeps the unrelated unsaved changes when the given keys are no longer valid" do
        with_configured_camera do |camera|
          FakeDriver.settings["mode"] = FakeDriver::Setting.new(:radio, "M", %w[M P])
          FakeDriver.settings["aperture"] = FakeDriver::Setting.new(:radio, "4", %w[4 8])
          FakeDriver.settings["focus"] = FakeDriver::Setting.new(:text, "auto")
          FakeDriver.after_set_config = -> : Nil {
            # Writable only in the manual mode
            readonly = FakeDriver.settings["mode"].value != "M"
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(readonly: readonly)
          }
          camera.preserving_config(:mode, :focus) do
            # The setting changes its type (i.e. along with the camera mode)
            FakeDriver.settings["focus"] = FakeDriver::Setting.new(:toggle, "0")
            camera.reload
            camera[:focus] = true
            camera[:aperture] = "8"
            # Changed on the camera itself (i.e. using its dial)
            FakeDriver.settings["mode"] = FakeDriver.settings["mode"].copy_with(value: "P")
            FakeDriver.settings["aperture"] = FakeDriver.settings["aperture"].copy_with(readonly: true)
          end
          FakeDriver.settings["mode"].value.should eq "M"
          camera[:aperture].value.should eq "8"
          camera[:aperture].changed?.should be_true
          camera[:focus].changed?.should be_false
        end
      end

      it "keeps the values failed to be restored as unsaved changes" do
        with_configured_camera do |camera|
          expect_raises(GPhoto2::Error) do
            camera.preserving_config do
              camera.update(iso: 400)
              FakeDriver.fail_set_config = true
            end
          end
          camera[:iso].value.should eq "100"
          camera.dirty?.should be_true

          FakeDriver.fail_set_config = false
          camera.save.should be_true
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end

      it "gives up on the settings which remain read-only" do
        with_configured_camera do |camera|
          camera.preserving_config do
            camera.update(iso: 400, owner: "Jane")
            FakeDriver.settings["owner"] = FakeDriver::Setting.new(:text, "Jane", readonly: true)
          end
          FakeDriver.settings["iso"].value.should eq "100"
          camera[:owner].value.should eq "Jane"
          camera.dirty?.should be_false
          FakeDriver.calls[:get_single_config].should eq 6
        end
      end

      it "restores the original values when the block raises" do
        with_configured_camera do |camera|
          expect_raises(::Exception, "oops") do
            camera.preserving_config do
              camera.update(iso: 400)
              raise "oops"
            end
          end
          FakeDriver.settings["iso"].value.should eq "100"
        end
      end
    end

    describe "#serialnumber" do
      it "returns the serial number" do
        with_configured_camera do |camera|
          camera.serialnumber.should eq "SN123"
        end
      end

      it "does not read the whole configuration" do
        with_configured_camera do |camera|
          camera.serialnumber.should eq "SN123"
          FakeDriver.calls[:get_config].should eq 0
          FakeDriver.calls[:get_single_config].should eq 1
        end
      end

      it "takes the serial number from the configuration read already" do
        with_configured_camera do |camera|
          camera.config
          camera.serialnumber.should eq "SN123"
          FakeDriver.calls[:get_config].should eq 1
          FakeDriver.calls[:get_single_config].should eq 0
        end
      end

      it "returns nil when the camera doesn't report it" do
        with_configured_camera do |camera|
          FakeDriver.settings.delete("serialnumber")
          camera.serialnumber.should be_nil
          camera.context.last_error.should be_nil
        end
      end

      it "raises when the driver does not report the setting" do
        with_configured_camera do |camera|
          FakeDriver.config_untouched = true
          expect_raises(GPhoto2::Error, "Camera did not report the setting: serialnumber") do
            camera.serialnumber
          end
        end
      end

      it "does not mistake callback exceptions for the lack of configuration" do
        with_configured_camera do |camera|
          camera.context.idle_callback = -> : Nil {
            raise GPhoto2::Error.from_code(:not_supported)
          }
          expect_raises(GPhoto2::Error) do
            camera.serialnumber
          end
        end
      end
    end
  end
end
