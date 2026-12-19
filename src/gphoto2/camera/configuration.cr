module GPhoto2
  class Camera
    # Provides access to camera configuration.
    module Configuration
      # Returns camera root configuration widget.
      #
      # NOTE: The configuration is read from the camera once, and kept until
      # reloaded (see `#reload`), or the connection to the camera is closed
      # (see `Camera#exit` and `Camera#close`). It's not updated with the changes
      # made by the camera itself, i.e. using its dials, due to the other
      # setting being saved, or the values changing on their own (like the
      # battery level), in which case it needs to be reloaded explicitly.
      getter window : CameraWidget::Window { get_config.as(CameraWidget::Window) }

      # Returns flattened `Hash` of camera attributes.
      #
      # ```
      # # List camera configuration keys.
      # camera.config.keys # => ["autofocusdrive", "manualfocusdrive", "controlmode", ...]
      # ```
      #
      # NOTE: The values reflect the state of the camera at the time of reading
      # these, use `#reload` to get the current ones (see `#window`).
      #
      # See also: `#[]` and `#[]=`
      getter config : Hash(String, CameraWidget::Base) { window.flatten }

      # Preserves config for a block call.
      #
      # ```
      # # Original values
      # camera[:aperture] # => 4
      # camera[:iso]      # => 400
      #
      # # Capture photo with different settings,
      # # while preserving original values
      # camera.preserving_config do
      #   1.upto(3) do |i|
      #     camera.update({
      #       aperture: 8,
      #       iso:      200 * i,
      #     })
      #     file = camera.capture
      #     file.save
      #   end
      # end
      #
      # # Original values are being preserved
      # camera[:aperture] # => 4
      # camera[:iso]      # => 400
      # ```
      #
      # Returns the value of the block.
      #
      # Raises `UnknownSettingError` if any of the given *keys* doesn't exist.
      #
      # NOTE: The configuration is read from the camera first, so that the
      # values preserved are the current ones, rather than the ones held locally
      # (see `#window`). Unsaved changes are kept. If more than the values have
      # changed on the camera meanwhile (i.e. the choices), the widgets returned
      # previously are no longer a part of the configuration, see `#[]`.
      def preserving_config(keys : Enumerable(String | Symbol)? = nil, &)
        # Taken from the camera, since the values held locally might be stale
        # (i.e. changed on the camera itself, since read)
        config_snapshot = {} of String => String
        refresh_config do |saved|
          # Unknown keys (i.e. typos) would otherwise go silently unpreserved
          saved = keys.to_h { |key| {key.to_s, fetch_widget(saved, key)} } if keys
          saved.each do |key, widget|
            # Read-only values (i.e. battery level, or the number of
            # available shots) can't be restored and change on their own.
            next if widget.readonly?

            # Use raw values, so that the empty ones (i.e. `None`) are restored too
            unless (value = widget.raw_value).nil?
              config_snapshot[key] = value.to_s
            end
          end
        end

        # Values changed before the block, but not saved yet, are restored as
        # such, rather than saved, with the camera getting its own values back
        unsaved_snapshot = config_snapshot.compact_map do |key, _|
          widget = self[key]
          {key, widget.raw_value.to_s} if widget.changed?
        end.to_h

        raised = false
        begin
          yield self
        rescue ex
          raised = true
          # Don't let a failed restore mask the original exception
          begin
            restore_config(config_snapshot)
          rescue
          ensure
            restore_unsaved(unsaved_snapshot)
          end
          raise ex
        ensure
          # NOTE: `ensure` also covers leaving the block with `break`
          unless raised
            begin
              restore_config(config_snapshot)
            ensure
              restore_unsaved(unsaved_snapshot)
            end
          end
        end
      end

      # :nodoc:
      def preserving_config(*keys, &)
        preserving_config(keys) { |camera| yield camera }
      end

      # Reloads camera configuration.
      #
      # All unsaved changes will be lost.
      #
      # ```
      # camera[:iso] # => 800
      # camera[:iso] = 200
      # camera.reload
      # camera[:iso] # => 800
      # ```
      #
      # NOTE: The widgets returned previously are updated as well, unless
      # something else than the values has changed (i.e. the choices), in which
      # case these are no longer a part of the configuration. When reading the
      # configuration fails, it's left as-is, along with the unsaved changes.
      def reload : Nil
        refresh_config(discard: true) { }
      end

      # Reloads the attribute identified by *key* and returns it.
      #
      # Unsaved change of the attribute will be lost, while the ones
      # of the other attributes are kept.
      #
      # ```
      # camera[:iso] # => 800
      # # ...changed on the camera itself
      # camera[:iso]        # => 800
      # camera.reload(:iso) # => 200
      # camera[:iso]        # => 200
      # ```
      #
      # Raises `UnknownSettingError` if the attribute doesn't exist (anymore).
      #
      # NOTE: Only the given attribute is read, if the camera driver supports
      # that, unless something else than its value has changed (i.e. its
      # choices, or being read-only), which takes reading the whole configuration.
      # The widgets returned previously are then no longer a part of it, so it's
      # best to use the returned one.
      def reload(key : String | Symbol) : CameraWidget::Base
        key = key.to_s

        # Without the configuration being read yet, there's nothing to update
        return self[key] unless @window

        if widget = self[key]?
          reloaded = single_config?(key, optional: true) do |saved|
            next false unless widget.same_definition?(saved)
            widget.load_value_from(saved)
            true
          end
          return widget if reloaded
        end

        refresh_config(discard: key) { }
        self[key]
      end

      # Returns the attribute identified by *key*.
      #
      # See: `#config`
      #
      # ```
      # camera[:whitebalance].to_s  # => "Automatic"
      # camera["whitebalance"].to_s # => "Automatic"
      # ```
      #
      # Raises `UnknownSettingError` if the attribute doesn't exist.
      #
      # NOTE: The value might be stale, use `#reload` to get the current one
      # (see `#window`).
      def [](key : String | Symbol) : CameraWidget::Base
        fetch_widget(config, key)
      end

      # :ditto:
      def []?(key : String | Symbol) : CameraWidget::Base?
        config[key.to_s]?
      end

      # Reads just the attribute identified by *key* from the camera, yields it,
      # and returns the value of the block.
      #
      # The configuration held locally (see `#config`) is neither read, nor
      # updated, so the unsaved changes are kept, including the one of the
      # attribute itself.
      #
      # ```
      # camera[:iso] = 200
      # camera.read_config(:iso, &.value) # => "800"
      # camera[:iso].value                # => "200"
      # camera.dirty?                     # => true
      # ```
      #
      # Raises `UnknownSettingError` if the attribute doesn't exist,
      # or `InvalidValueError` if the *key* contains a null byte.
      #
      # NOTE: The yielded widget is closed once the block returns, so take the
      # values needed within the block. Changes made to it are not saved, use
      # `#[]=` for that.
      #
      # NOTE: The whole configuration is read instead (without updating the one
      # held locally), when the driver doesn't support reading a single
      # attribute, or doesn't find it that way.
      #
      # NOTE: Drivers might cache the values on their own, i.e. the PTP one does
      # so for 2 seconds by default, so the recent changes might not be noticed
      # yet.
      def read_config(key : String | Symbol, & : CameraWidget::Base -> T) : T forall T
        key = key.to_s
        # libgphoto2 would see (and read) only the part before the null byte
        GPhoto2.check_no_null_byte!(key, "setting name")

        # Returns from within the block, so that its value being `nil`
        # is not mistaken for the missing widget
        single_config?(key) { |widget| return yield widget }

        # Some of the existing settings are reported as unknown when read on
        # their own, i.e. the Wi-Fi profiles by the PTP driver, or the buttons
        # by libgphoto2 itself (for the drivers not supporting that)
        saved_config do |saved|
          yield saved[key]? || raise UnknownSettingError.new(key)
        end
      end

      # Updates the attribute identified by *key* with the specified *value*.
      #
      # This marks the configuration as "dirty", meaning a call to `#save` is
      # needed to actually update the configuration on the camera.
      #
      # ```
      # camera["iso"] = 800
      # camera["f-number"] = "f/2.8"
      # camera["shutterspeed2"] = "1/60"
      # ```
      #
      # Raises `UnknownSettingError` if the attribute doesn't exist,
      # `ValuelessSettingError` if it has no value (see `CameraWidget::Base#has_value?`),
      # `ReadOnlySettingError` if it's read-only (see `CameraWidget::Base#readonly?`),
      # or `InvalidValueError` if the *value* is invalid for it (see `CameraWidget::Base#value=`).
      def []=(key : String | Symbol, value)
        widget = self[key]
        check_writable!(widget)

        widget.value = value
        flag_changed(widget)
        value
      end

      # Updates the attribute with the value of the given *widget*,
      # matched by its name.
      #
      # ```
      # iso = camera[:iso].as_radio
      # iso.value = iso.choices.first
      # camera << iso
      # ```
      #
      # Raises `UnknownSettingError` if the attribute doesn't exist,
      # `ValuelessSettingError` if it has no value (see `CameraWidget::Base#has_value?`),
      # `ReadOnlySettingError` if it's read-only (see `CameraWidget::Base#readonly?`),
      # or `InvalidValueError` if the value of the *widget* is invalid for it
      # (i.e. being of a different type, see `CameraWidget::Base#value=`).
      def <<(widget : CameraWidget::Base) : self
        own_widget = self[widget.name]
        check_writable!(own_widget)

        # Widgets not belonging to our configuration tree would be
        # ignored by `#save`, so their value needs to be copied over.
        own_widget.copy_value_from(widget) unless own_widget.same?(widget)

        flag_changed(own_widget)
        self
      end

      # Drivers (i.e. PTP) skip saving the read-only values, which would
      # make `#save` report these as saved, without any effect.
      private def check_writable!(widget : CameraWidget::Base) : Nil
        # Checked first, as the widgets without a value are reported
        # as such (when setting the value), regardless of `#readonly?`
        raise ValuelessSettingError.new(widget.name) unless widget.has_value?
        raise ReadOnlySettingError.new(widget.name) if widget.readonly?
      end

      # Flags the *widget* as changed, so that its value gets saved by `#save`.
      #
      # NOTE: libgphoto2 flags the widgets as changed only when their value
      # differs from the one held locally, which might not reflect the camera
      # state anymore (i.e. changed on the camera itself, since read), while
      # drivers (i.e. PTP) save just the flagged ones, so setting the value
      # held locally would be saved (and reported as such) without effect.
      private def flag_changed(widget : CameraWidget::Base) : Nil
        widget.changed = true
      end

      # Updates the configuration on the camera.
      #
      # ```
      # camera[:iso] = 800
      # camera.save # => true
      # camera.save # => false (nothing to update)
      # ```
      def save : Bool
        # NOTE: Same as `#dirty?`, but keeping the changed widgets around
        return false unless @window

        pending = config.select { |_, widget| widget.changed? }
        return false if pending.empty?

        begin
          set_config
        rescue ex
          keep_pending(pending)
          raise ex
        end

        # Drivers (i.e. PTP) clear the flags of the saved widgets themselves,
        # make sure none are left behind, so the config isn't dirty anymore.
        # NOTE: The rest of the widgets has been just checked to be unflagged.
        pending.each_value(&.changed = false)
        true
      end

      # Updates camera attributes from the given
      # `Hash`, `NamedTuple` or keyword arguments (`**kwargs`)
      # and saves the configuration.
      #
      # ```
      # camera[:iso]           # => 800
      # camera[:shutterspeed2] # => "1/30"
      #
      # # **kwargs
      # camera.update(iso: 400, shutterspeed2: "1/60")
      # # NamedTuple
      # camera.update({iso: 400, shutterspeed2: "1/60"})
      # # Hash
      # camera.update({"iso" => 400, "shutterspeed2" => "1/60"})
      #
      # camera[:iso]           # => 400
      # camera[:shutterspeed2] # => "1/60"
      # ```
      #
      # Raises the same errors as `#[]=` for any of the attributes, as well as
      # the `GPhoto2::Error`s raised by `#save`.
      #
      # NOTE: When any of the attributes can't be set (i.e. due to an invalid
      # value), the ones set before are reverted and the error is reraised.
      def update(attributes) : Bool
        previous = Array({CameraWidget::Base, typeof(self[""].raw_value), Bool}).new
        begin
          attributes.each do |key, value|
            widget = self[key]
            previous << {widget, widget.raw_value, widget.changed?}
            self[key] = value
          end
        rescue ex
          # Otherwise the values set so far would be saved along with any
          # subsequent `#save` (i.e. the one implicitly done by `#capture`)
          previous.reverse_each do |widget, raw_value, changed|
            widget.value = raw_value unless raw_value.nil?
            # Restoring the value marks it as changed again, which would
            # make drivers save it along with the next `#save`
            widget.changed = changed
          end
          raise ex
        end
        save
      end

      # :nodoc:
      def update(**attributes)
        update(attributes)
      end

      # Returns `true` if any attributes have unsaved changes, including
      # the ones changed on the widgets directly (i.e. using
      # `CameraWidget::Base#value=` or `CameraWidget::Radio#>>`).
      #
      # ```
      # camera.dirty? # => false
      # camera[:iso] = 400
      # camera.dirty? # => true
      # ```
      def dirty? : Bool
        return false unless @window

        # Changes are tracked by the flags of the widgets (see `#flag_changed`)
        config.each_value.any?(&.changed?)
      end

      # Flags the *widgets* whose values didn't make it to the camera
      # as changed again, so that they're saved by the next `#save`.
      #
      # NOTE: Drivers (i.e. PTP, for Canon EOS cameras) clear the flags of
      # the widgets they failed to save too, without telling which ones
      # were saved, hence the comparison with the values on the camera.
      private def keep_pending(widgets : Hash(String, CameraWidget::Base)) : Nil
        # The values as saved on the camera, or `nil` if these can't be told,
        # in which case all of the *widgets* are flagged again. Failures are
        # tolerated, since it's called on the way out of a failed `#save`,
        # whose exception must not be masked.
        saved_values =
          begin
            saved_config do |saved|
              widgets.to_h { |key, _| {key, saved[key]?.try(&.raw_value.to_s)} }
            end
          rescue
          end

        widgets.each do |key, widget|
          next if widget.changed?
          if saved_values && (saved_value = saved_values[key])
            next if saved_value == widget.raw_value.to_s
          end
          widget.changed = true
        end
      end

      private def restore_config(snapshot : Hash(String, String)) : Nil
        # Unsaved values don't reflect the camera state, in which case
        # the values need to be compared with the ones on the camera too
        diff =
          if dirty?
            saved_config { |saved| config_diff(snapshot, saved) }
          else
            config_diff(snapshot, config)
          end
        return if diff.empty?

        # Unsaved changes of the other settings must not be saved along with
        # the restored ones (see `#save`), so these are set aside meanwhile
        reloaded = false

        unrelated = config.select { |key, widget| !diff.has_key?(key) && widget.changed? }
        unrelated_values = unrelated.transform_values(&.raw_value)
        unrelated.each_value(&.changed = false)

        begin
          begin
            save_values diff, unrelated, unrelated_values
          rescue ex : GPhoto2::Error
            # Cancelled operations (see `Context#cancel_callback`) must not be retried
            raise ex if ex.result.cancel?

            reload
            reloaded = true
            # Reloaded settings might be gone (or read-only) as well
            save_values diff, unrelated, unrelated_values
          end
        ensure
          keep_unsaved(unrelated, unrelated_values, reloaded)
        end
      end

      # Sets the *values* once again and saves them, skipping the ones
      # which can't be set anymore (see `#reapply_value`), so that these
      # don't keep the others from being restored.
      #
      # The unsaved changes of the skipped ones (i.e. made within the block
      # of `#preserving_config`, after the setting changed its type) must not
      # be saved along with the restored ones either, so these are set aside
      # into *aside* (and *aside_values*), the same way as the unrelated ones
      # (see `#restore_config`).
      private def save_values(values : Hash(String, String), aside, aside_values) : Nil
        values.each do |key, value|
          next if reapply_value(key, value, flag: true)
          next unless (widget = self[key]?) && widget.changed?

          aside[key] = widget
          aside_values[key] = widget.raw_value
          widget.changed = false
        end
        save
      end

      # Returns the values of the *snapshot* which differ from the ones held
      # locally, or from the ones in the *saved* configuration.
      private def config_diff(snapshot : Hash(String, String), saved : Hash(String, CameraWidget::Base)) : Hash(String, String)
        snapshot.select do |key, value|
          # Settings might come and go (i.e. depending on the camera mode),
          # those which are gone (or became read-only, possibly on the camera
          # only, without being reloaded) can't be restored anymore
          next false if !(widget = self[key]?) || widget.readonly? ||
                        !(saved_widget = saved[key]?) || saved_widget.readonly?

          widget.raw_value.to_s != value ||
            saved_widget.raw_value.to_s != value
        end
      end

      # Sets the *values* as unsaved changes (once again), see `#preserving_config`.
      private def restore_unsaved(values : Hash(String, String)) : Nil
        values.each do |key, value|
          reapply_value(key, value, flag: true)
        end
      end

      # Marks the *widgets* as changed again, or (when the configuration has
      # been reloaded since, see `#reload`) sets their *values* once again.
      private def keep_unsaved(widgets, values, reloaded) : Nil
        return if widgets.empty?

        if reloaded
          values.each do |key, value|
            # Flagged as changed by libgphoto2 if it differs from the
            # reloaded one, otherwise there's nothing left to save
            reapply_value(key, value, flag: false) unless value.nil?
          end
        else
          widgets.each_value(&.changed = true)
        end
      end

      # Sets the *value* of the setting *key* once again (and flags it as
      # changed, if *flag* is set), unless the setting is gone, or isn't
      # writable anymore (see `CameraWidget::Base#writable?`), i.e. became
      # read-only meanwhile (depending on the camera mode).
      #
      # Returns `true` if the value has been set, `false` if it's been skipped.
      #
      # NOTE: The values not valid anymore (i.e. when their widget changed
      # type along with the camera mode) are skipped as well, since these
      # must neither keep the other values from being restored, nor mask
      # the original exception (when called from within `ensure`).
      private def reapply_value(key : String, value, *, flag : Bool) : Bool
        return false unless (widget = self[key]?) && widget.writable?

        widget.value = value
        flag_changed(widget) if flag
        true
      rescue InvalidValueError | GPhoto2::Error
        false
      end

      private def fetch_widget(widgets : Hash(String, CameraWidget::Base), key : String | Symbol) : CameraWidget::Base
        widgets[key.to_s]? || raise UnknownSettingError.new(key.to_s)
      end

      # Reads the configuration from the camera, updating the one held locally,
      # which is left as-is when that fails. Yields the configuration read,
      # before it's updated.
      #
      # Unsaved changes are kept, except for the one of the setting named
      # *discard*, or all of them, when it's `true`.
      private def refresh_config(discard : String | Bool = false, & : Hash(String, CameraWidget::Base) ->) : Nil
        saved_window = get_config.as(CameraWidget::Window)
        begin
          saved = saved_window.flatten
          yield saved
          update_config(saved_window, saved, discard)
        ensure
          # Allocated outside of the GC heap, see `#saved_config`
          saved_window.close unless saved_window.same?(@window)
        end
      end

      # Updates the configuration held locally with the *saved* one.
      #
      # NOTE: The widgets are updated in place, so that the ones returned
      # previously remain a part of the configuration (and are thus saved by
      # `#save`), unless there's more to update than the values (i.e. the
      # choices, which can't be replaced), which takes replacing all of them.
      private def update_config(saved_window, saved, discard) : Nil
        unless @window
          @window, @config = saved_window, saved
          return
        end

        kept = config.select do |key, widget|
          discard != true && discard != key && widget.changed?
        end

        if same_definitions?(config, saved)
          config.each do |key, widget|
            widget.load_value_from(saved[key]) unless kept.has_key?(key)
          end
          return
        end

        kept_values = kept.transform_values(&.raw_value)
        # NOTE: The previous widget tree is not freed explicitly, since its
        # widgets might still be in use; it gets freed by the GC instead.
        @window, @config = saved_window, saved

        kept_values.each do |key, value|
          reapply_value(key, value, flag: true) unless value.nil?
        end
      end

      private def same_definitions?(widgets, others) : Bool
        widgets.size == others.size && widgets.all? do |key, widget|
          (other = others[key]?) && widget.same_definition?(other)
        end
      end

      private def reset : Nil
        @window = nil
        @config = nil
      end

      # Returns the widget of the given *name*, as set on the camera, or `nil`
      # if there's no such widget (or the camera driver doesn't support
      # configuration at all), without reading the whole configuration,
      # which takes a while with some of the drivers (i.e. PTP).
      #
      # NOTE: The widget doesn't belong to the configuration tree (see
      # `#window`) but owns its memory, so it's best to close it after use
      # (or to pass a block, closing it upon return).
      #
      # See `#read_widget` for the *optional* ones.
      private def single_config?(name : String, *, optional : Bool = false) : CameraWidget::Base?
        # Unknown names are reported as such by the drivers (i.e. PTP),
        # as well as by libgphoto2 itself, for the drivers reading the
        # whole configuration instead.
        read_widget("the setting: #{name}", :not_supported, :bad_parameters, optional: optional) do |widget|
          LibGPhoto2.gp_camera_get_single_config(self, name, widget, context)
        end
      end

      # Same as `#single_config?`, but yields the widget, closing it upon
      # return, and returns the value of the block, or `nil` if there's
      # no such widget.
      #
      # NOTE: The widget is closed right away, since it's allocated outside
      # of the GC heap, and therefore doesn't trigger garbage collection.
      private def single_config?(name : String, *, optional : Bool = false, &)
        return unless widget = single_config?(name, optional: optional)
        begin
          yield widget
        ensure
          widget.close
        end
      end

      # Yields the configuration as set on the camera (rather than the one
      # held locally, see `#config`), returning the value of the block.
      #
      # NOTE: Its widget tree is freed upon return, since it's allocated
      # outside of the GC heap, and therefore doesn't trigger garbage collection.
      private def saved_config(& : Hash(String, CameraWidget::Base) -> T) : T forall T
        saved_window = get_config
        begin
          yield saved_window.flatten
        ensure
          saved_window.close
        end
      end

      private def get_config : CameraWidget::Base
        read_widget("its configuration") do |window|
          LibGPhoto2.gp_camera_get_config(self, window, context)
        end.not_nil!
      end

      # Returns the widget filled in by the call made in the block, or `nil`
      # for the *tolerated* errors (see `Context#check?`), raising
      # when it's not filled in, naming the *subject* read, unless *optional*.
      #
      # NOTE: Drivers (i.e. PTP) might report success without filling it in,
      # when failed to read the value of a single setting.
      private def read_widget(subject : String, tolerated : Enumerable(Result) = Slice(Result).empty, *, optional : Bool = false, & : LibGPhoto2::CameraWidget** -> Int32) : CameraWidget::Base?
        # Null-initialized (unlike `out` variables), since drivers aren't
        # guaranteed to set it, which would leave it pointing to garbage
        widget = Pointer(LibGPhoto2::CameraWidget).null
        rc = yield pointerof(widget)
        begin
          return unless context.check?(rc, &.in?(tolerated))

          if widget.null?
            return if optional
            raise Error.new("Camera did not report #{subject}", :error)
          end
          CameraWidget.factory(widget)
        rescue ex
          # The widget (tree) is ours after a successful call (even when one
          # of the callbacks raised), until owned by the wrapper (see `.factory`)
          if GPhoto2.check?(rc) && !widget.null?
            LibGPhoto2.gp_widget_free(widget)
          end
          raise ex
        end
      end

      # :ditto:
      private def read_widget(subject : String, *tolerated : Result, optional : Bool = false, & : LibGPhoto2::CameraWidget** -> Int32) : CameraWidget::Base?
        read_widget(subject, tolerated, optional: optional) { |widget| yield widget }
      end

      private def set_config
        context.check! \
          LibGPhoto2.gp_camera_set_config(self, window, context)
      end
    end
  end
end
