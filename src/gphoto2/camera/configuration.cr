module GPhoto2
  class Camera
    # Provides access to camera configuration.
    module Configuration
      # Number of times to check for the settings to become writable,
      # enough to outlast the cache of the PTP driver (2 seconds by default).
      private AWAIT_ATTEMPTS = 6

      # :nodoc:
      #
      # Time between the checks for the settings to become writable.
      class_property await_interval : Time::Span = 500.milliseconds

      # Intervals left to await the settings to become writable (see
      # `#await_writable`), shared by all of the phases of the restore (see
      # `#restore_preserved`), so that these don't add up, and renewed by saving
      # the restored values, which might make the others writable (i.e. the
      # camera mode).
      private class AwaitBudget
        @intervals : Int32 = AWAIT_ATTEMPTS - 1
        # Settings found not writable, with nothing saved nor awaited since,
        # which are thus not checked again until then
        getter unwritable = Set(String).new

        def renew : Nil
          @intervals = AWAIT_ATTEMPTS - 1
          unwritable.clear
        end

        # Takes one of the intervals, if any are left, returning `true` if so.
        def take : Bool
          return false unless @intervals.positive?
          @intervals -= 1
          unwritable.clear
          true
        end
      end

      # Number of the settings read one by one at most, rather than reading
      # the whole configuration at once, which takes a while with some of the
      # drivers (i.e. PTP), but so does reading each of the settings.
      #
      # NOTE: Measured with Canon EOS 5D Mark III (82 settings), reading the
      # whole configuration takes as long as reading 4.4 settings one by one
      # once the PTP driver cache has expired, and 2.2 settings within it.
      private SINGLE_READS_MAX = 3

      # Names of the settings saved within each of the running
      # `#preserving_config` blocks (which might be nested).
      @saved_keys = [] of Set(String)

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
      # NOTE: Without the *keys*, only the settings saved within the block are
      # restored, so the ones changed by the camera itself (i.e. using its dials,
      # or due to the other setting being saved) are left alone. The given *keys*
      # are restored regardless of what has changed them. Changes left unsaved
      # within the block are discarded, only the ones of the given *keys* when
      # these are given (the other settings are left alone).
      #
      # NOTE: Settings which can't be restored at first, i.e. being read-only
      # in the current camera mode, are awaited once the others are restored,
      # for up to 2.5 seconds since the last one restored, and skipped if still
      # not writable.
      #
      # NOTE: When restoring fails (reading the configuration, or saving the
      # restored values), these are kept as unsaved changes (see `#dirty?`),
      # so that the next `#save` (i.e. the one done by `#capture`) completes
      # the restore. The unsaved changes made before the block take precedence
      # though (see below), being the ones meant to be saved eventually. Both
      # are kept only as long as the configuration is held locally, or can be
      # read once again, so not when the connection to the camera is closed
      # within the block (see `Camera#exit`), and reading it fails afterwards.
      #
      # NOTE: Actions (i.e. `bulb` or `movie`) are not stopped when leaving the
      # block, since drivers don't report whether these are running, so use
      # `ensure` within the block to do so.
      #
      # NOTE: The configuration is read from the camera first, so that the
      # values preserved are the current ones, rather than the ones held locally
      # (see `#window`). Unsaved changes are kept, except for the ones of the
      # settings read-only on the camera by then (i.e. in the current camera
      # mode), which can't be saved, and the ones of the preserved settings are
      # kept even when the connection to the camera is closed within the block
      # (see `Camera#exit`), as long as the configuration can be read once
      # again by then (see above). If more than the values have changed on the
      # camera meanwhile (i.e. the choices), the widgets returned previously
      # are no longer a part of the configuration, see `#[]`.
      def preserving_config(keys : Enumerable(String | Symbol)? = nil, &)
        # Taken from the camera, since the values held locally might be stale
        # (i.e. changed on the camera itself, since read)
        config_snapshot = {} of String => String
        # Names of the given *keys*, including the read-only ones (not in the
        # snapshot), whose unsaved changes are discarded nonetheless
        given_keys = nil
        refresh_config do |saved|
          if keys
            # Unknown keys (i.e. typos) would otherwise go silently unpreserved
            saved = keys.to_h { |key| {key.to_s, fetch_widget(saved, key)} }
            given_keys = saved.keys.to_set
          end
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

        saved_keys = Set(String).new
        restore = -> {
          restore_preserved(config_snapshot, unsaved_snapshot, saved_keys, given_keys)
        }

        raised = false
        begin
          track_saved_keys(saved_keys) { yield self }
        rescue ex
          raised = true
          # Don't let a failed restore mask the original exception
          begin
            restore.call
          rescue
          end
          raise ex
        ensure
          # NOTE: `ensure` also covers leaving the block with `break`
          restore.call unless raised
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
      # something else than the values and read-only flags of the settings has
      # changed (i.e. the choices, or the read-only flags of the sections), in
      # which case these are no longer a part of the configuration. When reading the
      # configuration fails, it's left as-is, along with the unsaved changes.
      #
      # NOTE: Drivers might cache the values on their own, i.e. the PTP one does
      # so for 2 seconds by default (see the `cachetime` setting of `ptp2` in
      # `~/.gphoto/settings`), so the recent changes might not be noticed yet.
      def reload : Nil
        refresh_config(discard: true)
      end

      # Reloads the attribute identified by *key* and returns it.
      #
      # Unsaved change of the attribute will be lost, while the ones
      # of the other attributes are kept (see `#read_config` for keeping it).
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
      # that, unless something else than its value and read-only flag has
      # changed (i.e. its choices), which takes reading the whole configuration.
      # The widgets returned previously are then no longer a part of it, so it's
      # best to use the returned one.
      #
      # NOTE: The recent changes might not be noticed yet, see `#reload`.
      def reload(key : String | Symbol) : CameraWidget::Base
        key = key.to_s

        # Without the configuration being read yet, there's nothing to update
        return self[key] unless @window

        refresh_config(discard: key) unless reload_single(key)
        self[key]
      end

      # Reads just the setting *key* from the camera, updating the one held
      # locally, unless it takes reading the whole configuration instead (see
      # `#reload`), i.e. when the setting is missing, more than its value and
      # read-only flag have changed, or it's not supported by the driver,
      # returning `false` then.
      private def reload_single(key : String) : Bool
        return false unless self[key]?

        !!single_config?(key, allow_unreported: true) { |saved| load_single(key, saved) }
      end

      # Updates the setting *key* held locally with the *saved* one, read on
      # its own, unless it takes reading the whole configuration instead (see
      # `#reload_single`), returning `false` then.
      private def load_single(key : String, saved : CameraWidget::Base) : Bool
        return false unless (widget = self[key]?) && widget.same_definition?(saved)

        widget.load_readonly_from(saved)
        widget.load_value_from(saved)
        true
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
      # (see `#window`), or `#read_config` to read it, keeping the unsaved
      # changes.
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
      # attribute, or doesn't find, or report it that way.
      #
      # NOTE: The recent changes might not be noticed yet, see `#reload`.
      def read_config(key : String | Symbol, & : CameraWidget::Base -> T) : T forall T
        key = key.to_s
        # libgphoto2 would see (and read) only the part before the null byte
        GPhoto2.check_no_null_byte!(key, "setting name")

        # Returns from within the block, so that its value being `nil`
        # is not mistaken for the missing widget
        single_config?(key, allow_unreported: true) { |widget| return yield widget }

        # Some of the existing settings are reported as unknown when read on
        # their own, i.e. the Wi-Fi profiles by the PTP driver, or the buttons
        # by libgphoto2 itself (for the drivers not supporting that), while
        # others aren't reported at all when failed to read their values
        # (see `#read_widget`), as with reading these again (see `#reload`)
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
          # Some might get saved even when it fails
          saved = keep_pending(pending)
          @saved_keys.each(&.concat(saved))
          raise ex
        end
        @saved_keys.each(&.concat(pending.keys))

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
      # Returns the names of the ones which might have been saved, including
      # the ones whose values on the camera can't be told (i.e. missing).
      #
      # NOTE: Drivers (i.e. PTP, for Canon EOS cameras) clear the flags of
      # the widgets they failed to save too, without telling which ones
      # were saved, hence the comparison with the values on the camera.
      private def keep_pending(widgets : Hash(String, CameraWidget::Base)) : Array(String)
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

        saved = [] of String
        widgets.each do |key, widget|
          # Missing ones (i.e. left out by the driver for a while) might have
          # been saved as well, and so are flagged again, along with the ones
          # which haven't been saved
          saved_value = saved_values.try(&.[key])
          if saved_value.nil? || saved_value == widget.raw_value.to_s
            saved << key
            next if saved_value
          end
          widget.changed = true unless widget.changed?
        end
        saved
      end

      # Returns the raw values of the settings with unsaved changes.
      private def unsaved_values : Hash(String, String)
        return {} of String => String unless @window

        config.compact_map do |key, widget|
          next unless widget.changed?
          next if (value = widget.raw_value).nil?
          {key, value.to_s}
        end.to_h
      end

      # Restores the *snapshot* taken by `#preserving_config`, all of it when
      # the keys are given (*given_keys*), otherwise just the settings saved
      # within the block (*saved_keys*), and sets the *unsaved* changes made
      # before the block once again.
      private def restore_preserved(snapshot : Hash(String, String), unsaved : Hash(String, String), saved_keys : Set(String), given_keys : Set(String)?) : Nil
        unrelated = {} of String => String
        budget = AwaitBudget.new
        begin
          # Unsaved changes of the settings not given explicitly are left
          # alone, but these might get dropped when reading the configuration
          # (by the discard, or the restore) while being read-only meanwhile
          # (i.e. due to the camera mode), see `#update_config`
          if given_keys
            unrelated = unsaved_values.reject { |key, _| given_keys.includes?(key) }
          end
          discarded = discard_unsaved(snapshot, only: given_keys)
          # Keys given explicitly are restored regardless of being saved
          restored = given_keys ? snapshot : snapshot.select(saved_keys)
          if restored.empty?
            reload_discarded(discarded)
          else
            # Reads the configuration first anyway
            restore_config restored, budget: budget
          end
        rescue ex
          # Cancelled operations (see `Context#cancel_callback`) must not be
          # followed by awaiting the settings once again
          cancelled = ex.is_a?(GPhoto2::Error) && ex.result.cancel?
          # Don't let a cancelled await mask the failed restore
          begin
            restore_unsaved(unsaved.merge(unrelated), await: (budget unless cancelled))
          rescue
          end
          raise ex
        end
        restore_unsaved(unsaved.merge(unrelated), await: budget)
      end

      # Adds the names of the settings saved within the block to *keys*.
      private def track_saved_keys(keys : Set(String), &)
        @saved_keys << keys
        begin
          yield
        ensure
          # Compared by identity, since the sets of the nested calls might be equal
          @saved_keys.reject!(&.same?(keys))
        end
      end

      # Reverts the unsaved changes of the settings to the values of the *snapshot*,
      # without saving them, since the camera doesn't know about the changes.
      # With *only*, just the changes of the settings named are reverted.
      #
      # Returns the names of the settings discarded, along with whether these
      # have been reverted, which need to be read from the camera, unless the
      # configuration is read anyway (see `#restore_config`), since their values
      # held locally might be stale (see `#reload_discarded`).
      private def discard_unsaved(snapshot : Hash(String, String), *, only : Set(String)?) : Hash(String, Bool)
        return {} of String => Bool unless @window

        config.compact_map do |key, widget|
          next unless widget.changed?
          next if only && !only.includes?(key)

          # Not reverted when the setting is missing from the *snapshot* (i.e.
          # appeared within the block, or read-only or without a value before),
          # or the value is not valid anymore (i.e. when the widget changed type)
          value = snapshot[key]?
          reverted = !!value && reapply_value(key, value, flag: false)
          widget.changed = false
          {key, reverted}
        end.to_h
      end

      # Reads the *discarded* settings from the camera (see `#discard_unsaved`),
      # since the values reverted to might be stale (i.e. when reloaded within
      # the block), which is the best effort, unlike for the ones not reverted,
      # holding the values discarded meanwhile.
      #
      # NOTE: These are read one by one, unless there are more of them than
      # `SINGLE_READS_MAX`, or it takes reading the whole configuration
      # anyway (see `#reload_single`), which is then read once for all.
      private def reload_discarded(discarded : Hash(String, Bool)) : Nil
        remaining = discarded.dup
        if discarded.size <= SINGLE_READS_MAX
          discarded.each do |key, reverted|
            begin
              break unless reload_single(key)
            rescue ex : GPhoto2::Error
              # Cancelled operations (see `Context#cancel_callback`) are reported
              raise ex if !reverted || ex.result.cancel?
            end
            remaining.delete(key)
          end
        end
        return if remaining.empty?

        begin
          refresh_config
        rescue ex : GPhoto2::Error
          raise ex if !remaining.values.all? || ex.result.cancel?
        end
      end

      # Restores the values of the *snapshot* which differ from the ones on the
      # camera, expecting no unsaved changes of these (see `#discard_unsaved`).
      #
      # NOTE: Settings might come and go, or become read-only, depending on the
      # others (i.e. the camera mode), or fail to be read while the camera is busy,
      # so when there are any which can't be restored, these are awaited (see
      # *budget*), and the restore is tried again for as long as any of them
      # become writable (i.e. once the camera mode is restored).
      private def restore_config(snapshot : Hash(String, String), *, budget : AwaitBudget) : Nil
        return if snapshot.empty?

        # Bounded, in case the settings keep changing each other back
        attempts = snapshot.size + 1
        attempts.times do |attempt|
          begin
            refresh_config
          rescue ex
            # Which of the values differ from the ones on the camera can't be
            # told, so all of them are kept as unsaved changes, completing the
            # restore with the next `#save` (see `#preserving_config`)
            restore_unsaved(snapshot)
            raise ex
          end

          # Missing settings are never unchanged, even when their value was empty
          changed = snapshot.reject { |key, value| self[key]?.try(&.raw_value.to_s) == value }
          diff = changed.select { |key, _| self[key]?.try(&.writable?) }
          # Renewed only when any of the values has been saved, rather than
          # skipped (i.e. no longer valid), see `#save_values`
          saved = !diff.empty? && save_restored(diff)
          budget.renew if saved

          skipped = skipped_keys(changed, diff)
          # Neither awaited nor verified once out of the attempts, with no
          # restore to follow
          return if attempt == attempts - 1
          if skipped.empty?
            # Saving might have changed the other settings, either matching
            # before, or saved along (i.e. the camera adjusting these along
            # with its mode), which are then compared once again
            return unless saved && snapshot.size > 1
            next
          end
          return if await_writable(skipped, budget).empty?
        end
      end

      # Returns the names of the *changed* settings which haven't been restored
      # for not being writable, either before saving the *diff*, or once
      # reloaded after the save failed (see `#save_restored`), or gone, rather
      # than having their values no longer valid (i.e. when their widget
      # changed type), which can't be restored at all.
      private def skipped_keys(changed : Hash(String, String), diff : Hash(String, String)) : Array(String)
        changed.compact_map do |key, value|
          next key unless diff.has_key?(key)
          widget = self[key]?
          key unless widget && (widget.writable? || widget.raw_value.to_s == value)
        end
      end

      # Waits for the settings to become writable on the camera, returning the
      # names of the ones found writable, as soon as any of them did (since
      # restoring these might make the others writable as well), or an empty
      # array once the *budget* is used up.
      #
      # Read one by one, the first one found writable is returned right away,
      # while reading the whole configuration tells all of them at once.
      #
      # With *loaded*, the ones found writable by reading each of them are
      # updated locally as well (see `#reload_single`), so that these aren't
      # read once again, telling whether that worked (see `#writable_on_camera?`).
      #
      # NOTE: Drivers might cache the settings (see `#reload`), and thus report
      # them as read-only for a while after changing the camera mode.
      private def await_writable(keys : Array(String), budget : AwaitBudget, *, loaded : Hash(String, Bool)? = nil) : Array(String)
        loop do
          # Settings found not writable aren't checked again until awaited,
          # since each check takes reading the whole configuration with some
          # of the drivers (the ones not supporting reading a single setting)
          candidates = keys.reject { |key| budget.unwritable.includes?(key) }
          if candidates.size > SINGLE_READS_MAX
            # Many of them are read at once, rather than one by one
            unknown = candidates
          else
            unknown = [] of String
            candidates.each do |key|
              case writable_on_camera?(key, loaded)
              in true  then return [key]
              in false then budget.unwritable << key
              in nil   then unknown << key
              end
            end
          end
          unless unknown.empty?
            # Read once for all of the ones which can't be told otherwise
            # (or are too many to be read one by one)
            writable = writable_in_config(unknown)
            return writable unless writable.empty?
            budget.unwritable.concat(unknown)
          end
          return [] of String unless budget.take
          sleep Configuration.await_interval
        end
      end

      # Returns `true` if the setting *key* is writable on the camera, `false`
      # when it's not, or can't be read at the moment, and `nil` when it can't
      # be told by reading the single setting (i.e. not supported by the
      # driver, or failed to read its value, see `#single_config?`), or it's
      # missing, which takes reading the whole configuration instead.
      #
      # With *loaded*, the writable one is updated locally as well, recording
      # whether that worked, or takes reading the whole configuration instead
      # (see `#load_single`).
      private def writable_on_camera?(key : String, loaded : Hash(String, Bool)? = nil) : Bool?
        # The camera might be busy, i.e. while switching the mode
        tolerating_failure(false) do
          single_config?(key, allow_unreported: true) do |saved|
            next false unless saved.writable?
            loaded[key] = load_single(key, saved) if loaded
            true
          end
        end
      end

      # Returns the names of the settings *keys* writable on the camera, as told
      # by reading the whole configuration, none if it can't be read at the moment.
      private def writable_in_config(keys : Array(String)) : Array(String)
        tolerating_failure([] of String) do
          saved_config do |saved|
            keys.select { |key| saved[key]?.try(&.writable?) }
          end
        end
      end

      # Saves the *diff* only, without the unsaved changes of the other settings.
      #
      # Returns `true` if any of the values has been saved (see `#save`).
      private def save_restored(diff : Hash(String, String)) : Bool
        # Unsaved changes of the other settings must not be saved along with
        # the restored ones (see `#save`), so these are set aside meanwhile
        unrelated = config.select { |_, widget| widget.changed? }
        unrelated_values = unrelated.transform_values(&.raw_value)
        unrelated.each_value(&.changed = false)

        reloaded = false
        begin
          begin
            save_values diff
          rescue ex : GPhoto2::Error
            # Cancelled operations (see `Context#cancel_callback`) must not be retried
            raise ex if ex.result.cancel?

            reload
            reloaded = true
            # Reloaded settings might be gone (or read-only) as well
            save_values diff
          end
        ensure
          keep_unsaved(unrelated, unrelated_values, reloaded)
        end
      end

      # Sets the *values* once again and saves them, skipping the ones
      # which can't be set anymore (see `#reapply_value`), so that these
      # don't keep the others from being restored.
      #
      # Returns `true` if any of the values has been saved (see `#save`).
      private def save_values(values : Hash(String, String)) : Bool
        restore_unsaved(values)
        save
      end

      # Sets the *values* as unsaved changes (once again), see `#preserving_config`.
      #
      # With *await*, the settings which can't be set are awaited for (see
      # `#await_writable`), since these might become writable again along with
      # the ones just restored (i.e. the camera mode), unnoticed locally yet.
      private def restore_unsaved(values : Hash(String, String), *, await : AwaitBudget? = nil) : Nil
        skipped = values.reject { |key, value| reapply_value(key, value, flag: true) }
        return if !await || skipped.empty?

        # Best effort, since it's called on the way out of `#preserving_config`,
        # unless cancelled (see `Context#cancel_callback`), which is reported
        tolerating_failure(nil) do
          # Awaited for as long as any of them become writable, since these
          # might do so at different times, each one reloaded once at most
          # (unless lost once set, see below), so that the ones writable, but
          # not anymore once reloaded, or with the values no longer valid
          # (i.e. when their widget changed type), don't keep the others
          # from being awaited
          reloaded = Set(String).new
          # Ones found writable at any point, telling apart the rounds which
          # get further (with any found writable for the first time)
          attempted = Set(String).new
          # Ones set already, but lost along with reading the whole
          # configuration, which are awaited once again, once at most until
          # the restore gets further, so that it stays bounded, while the
          # ones lost after it did (i.e. once again) aren't left out
          requeued = Set(String).new
          # Ones found writable by reading each of them, along with whether
          # these have been updated locally that way (see `#await_writable`)
          loaded = {} of String => Bool
          loop do
            awaited = skipped.keys.reject { |name| reloaded.includes?(name) }
            return if awaited.empty?
            loaded.clear
            writable = await_writable(awaited, await, loaded: loaded)
            return if writable.empty?
            # Recorded upfront, so that the ones gone meanwhile count as well
            reloaded.concat(writable)
            # Got further with any of these found writable for the first time
            attempted_before = attempted.size
            attempted.concat(writable)
            requeued.clear if attempted.size > attempted_before
            if reload_writable(writable, loaded)
              # The unsaved changes of the settings read-only by then are lost
              # along with reading the whole configuration (see `#reload`),
              # including the ones set already, so all of these are set again
              restored = values.keys.reject { |name| skipped.has_key?(name) }
              skipped = values.reject { |name, value| reapply_value(name, value, flag: true) }
              restored.each do |name|
                next unless skipped.has_key?(name)
                reloaded.delete(name) if requeued.add?(name)
              end
            else
              skipped.reject! { |name, value| reapply_value(name, value, flag: true) }
            end
            return if skipped.empty?
          end
        end
      end

      # Reloads the settings *keys* found writable, one by one, or reading the
      # whole configuration at once for more of them than `SINGLE_READS_MAX`,
      # or when it takes that (see `#reload`), returning `true` if so.
      #
      # The ones *loaded* already, read while awaited (see `#await_writable`),
      # aren't read once again, nor are the ones taking reading the whole
      # configuration read on their own.
      #
      # NOTE: When reading the whole configuration fails, each of them is read
      # instead, since that might still work, the ones failing to be read
      # left as-is, so that these don't keep the others from being restored.
      private def reload_writable(keys : Array(String), loaded : Hash(String, Bool)) : Bool
        if keys.size <= SINGLE_READS_MAX
          # Just the settings found writable are read, unless more than their
          # values and read-only flags have changed, the others being awaited
          stale = keys.any? { |key| loaded.fetch(key) { reload_writable_single(key) } == false }
          return false unless stale
        end
        begin
          # Unsaved changes of the writable settings are kept
          refresh_config
          true
        rescue ex : GPhoto2::Error
          # Cancelled operations (see `Context#cancel_callback`) must not be retried
          raise ex if ex.result.cancel?
          # Left as-is, besides the ones read, which can't take reading
          # the whole configuration once again (see `#reload`)
          keys.each { |key| reload_writable_single(key) unless loaded.has_key?(key) }
          false
        end
      end

      # Reads just the setting *key* found writable (see `#reload_single`),
      # returning `nil` when it can't be read at the moment, leaving it as-is.
      private def reload_writable_single(key : String) : Bool?
        tolerating_failure(nil) { reload_single(key) }
      end

      # Returns the value of the block, or the *fallback* when it fails,
      # unless cancelled (see `Context#cancel_callback`), which is reraised,
      # since cancelled operations must not be retried.
      private def tolerating_failure(fallback : T, & : -> U) : T | U forall T, U
        yield
      rescue ex : GPhoto2::Error
        raise ex if ex.result.cancel?
        fallback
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

      # :ditto:
      private def refresh_config(discard : String | Bool = false) : Nil
        refresh_config(discard) { }
      end

      # Updates the configuration held locally with the *saved* one.
      #
      # NOTE: The widgets are updated in place, so that the ones returned
      # previously remain a part of the configuration (and are thus saved by
      # `#save`), unless there's more to update than the values and read-only
      # flags (i.e. the choices, which can't be replaced), which takes
      # replacing all of them.
      private def update_config(saved_window, saved, discard) : Nil
        unless @window
          @window, @config = saved_window, saved
          return
        end

        kept = config.select do |key, widget|
          discard != true && discard != key && widget.changed?
        end

        if window.same_tree?(saved_window)
          config.each do |key, widget|
            other = saved[key]
            widget.load_readonly_from(other)
            # Unsaved changes of the read-only settings (i.e. in the current
            # camera mode) can't be saved, see `#reapply_value`
            next if kept.has_key?(key) && widget.writable?
            widget.load_value_from(other)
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
      # With *allow_unreported*, the widget not reported by the driver (see
      # `#read_widget`) is returned as `nil` as well, rather than raising.
      private def single_config?(name : String, *, allow_unreported : Bool = false) : CameraWidget::Base?
        # Unknown names are reported as such by the drivers (i.e. PTP),
        # as well as by libgphoto2 itself, for the drivers reading the
        # whole configuration instead.
        read_widget("the setting: #{name}", :not_supported, :bad_parameters, allow_unreported: allow_unreported) do |widget|
          LibGPhoto2.gp_camera_get_single_config(self, name, widget, context)
        end
      end

      # Same as `#single_config?`, but yields the widget, closing it upon
      # return, and returns the value of the block, or `nil` if there's
      # no such widget.
      #
      # NOTE: The widget is closed right away, since it's allocated outside
      # of the GC heap, and therefore doesn't trigger garbage collection.
      private def single_config?(name : String, *, allow_unreported : Bool = false, &)
        return unless widget = single_config?(name, allow_unreported: allow_unreported)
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
      # when it's not filled in (not reported), naming the *subject* read,
      # unless *allow_unreported*, returning `nil` then as well.
      #
      # NOTE: Drivers (i.e. PTP) might report success without filling it in,
      # when failed to read the value of a single setting.
      private def read_widget(subject : String, tolerated : Enumerable(Result) = Slice(Result).empty, *, allow_unreported : Bool = false, & : LibGPhoto2::CameraWidget** -> Int32) : CameraWidget::Base?
        # Null-initialized (unlike `out` variables), since drivers aren't
        # guaranteed to set it, which would leave it pointing to garbage
        widget = Pointer(LibGPhoto2::CameraWidget).null
        rc = yield pointerof(widget)
        begin
          return unless context.check?(rc, &.in?(tolerated))

          if widget.null?
            return if allow_unreported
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
      private def read_widget(subject : String, *tolerated : Result, allow_unreported : Bool = false, & : LibGPhoto2::CameraWidget** -> Int32) : CameraWidget::Base?
        read_widget(subject, tolerated, allow_unreported: allow_unreported) { |widget| yield widget }
      end

      private def set_config
        context.check! \
          LibGPhoto2.gp_camera_set_config(self, window, context)
      end
    end
  end
end
