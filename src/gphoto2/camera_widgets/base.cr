require "../error"
require "../struct"

module GPhoto2
  class CameraWidget
    # Type of the widget (i.e. a text, or a toggle).
    alias Type = LibGPhoto2::CameraWidgetType

    # Represents a widget.
    abstract class Base
      include GPhoto2::Struct(LibGPhoto2::CameraWidget)

      # Returns parent widget, `nil` otherwise.
      getter parent : Base?

      macro inherited
        {% unless @type.abstract? %}
          {% factory_id = @type.name.gsub(/^(.+)::(.+)$/, "\\2").underscore %}

          ::GPhoto2::CameraWidget.widgets[{{ factory_id.stringify }}] = self

          class ::GPhoto2::CameraWidget::Base
            # Returns widget as `{{ factory_id.camelcase }}`, `nil` otherwise.
            def as_{{ factory_id }}? : {{ @type.name }}?
              self.as?({{ @type.name }})
            end

            # Returns widget as `{{ factory_id.camelcase }}`, raises otherwise.
            def as_{{ factory_id }} : {{ @type.name }}
              self.as({{ @type.name }})
            end
          end
        {% end %}
      end

      # Whether the widget tree memory is owned (and freed) by this widget.
      @owned : Bool

      # When *owned* is `nil`, root widgets (without *parent*) own their tree.
      #
      # Raises `ArgumentError` when *owned* is `true` for a child widget,
      # since its memory is owned (and freed) by its root widget.
      def initialize(ptr : LibGPhoto2::CameraWidget*, @parent = nil, *, owned : Bool? = nil)
        if owned && parent
          raise ArgumentError.new("Child widgets can't own their memory")
        end
        @owned = owned.nil? ? parent.nil? : owned
        super ptr
      end

      # Finalizes object by freeing allocated memory.
      def finalize
        close
      end

      # Frees allocated memory of the widget tree.
      #
      # NOTE: Child widgets are owned (and freed) by their root widget,
      # so calling this method on them does nothing.
      def close : Nil
        free if ptr? && @owned
      end

      # Raises if the widget, or (since child widgets point to the memory
      # owned by their root widget) any of its ancestors, has been closed.
      def to_unsafe : LibGPhoto2::CameraWidget*
        @parent.try &.to_unsafe
        @ptr || raise ClosedError.new("Widget has been closed")
      end

      # Returns `true` if the widget has readonly flag set.
      #
      # NOTE: Not memoized, since it's updated when reloading the configuration
      # (see `Camera#reload`), possibly through another wrapper of the widget.
      def readonly? : Bool
        # Any non-zero value is truthy in C
        get_readonly != 0
      end

      # Returns `true` if the widget has a value, which isn't the case for
      # the ones grouping the other widgets (`Window` and `Section`),
      # or performing an action (`Button`), raising `ValuelessSettingError`
      # when their value is read or set.
      def has_value? : Bool
        true
      end

      # Returns `true` if the widget value can be set, which requires it
      # to have one (see `#has_value?`), and not being read-only
      # (see `#readonly?`).
      def writable? : Bool
        has_value? && !readonly?
      end

      # Returns type of the widget.
      getter type : Type do
        get_type
      end

      # Returns widget numerical id.
      getter id : Int32 do
        get_id.to_i32
      end

      # Returns widget name.
      getter name : String do
        get_name.not_nil!
      end

      # Returns widget label.
      getter label : String do
        get_label.not_nil!
      end

      # Returns widget info if set.
      getter info : String do
        get_info.not_nil!
      end

      # Returns widget `value` unless it's empty or is known to be
      # an empty string, like `none`, or the widget has no value
      # (see `#has_value?`).
      def value?
        value if has_value?
      end

      # Returns widget value.
      #
      # Raises `ValuelessSettingError` for the widgets without a value
      # (see `#has_value?`), use `#value?` to get `nil` for these instead.
      def value
        value = get_value
        value unless empty_value?(value)
      end

      # Returns `true` for the values known to represent no value, which
      # (being strings) are given by the `Text` (and its subclasses) widgets.
      private def empty_value?(value) : Bool
        value.is_a?(String) &&
          (value.empty? || value.compare("none", case_insensitive: true).zero?)
      end

      # Sets widget value.
      #
      # Raises `InvalidValueError` if the *value* is invalid for the widget,
      # either by its type, or by its content (i.e. out of range),
      # or `ValuelessSettingError` for the widgets without a value
      # (see `#has_value?`).
      def value=(value)
        set_value(value)
        value
      rescue ex : ArgumentError
        # Raised by the standard library while converting the value
        # (i.e. `String#to_f32`), kept as the cause
        raise InvalidValueError.new(ex.message, ex)
      end

      # Returns widget children.
      def children : Array(Base)
        Array(Base).new(count_children) { |i| get_child(i) }
      end

      # Returns flat structure of widget `#children`.
      def flatten(map = {} of String => Base) : Hash(String, Base)
        case type
        when .window?, .section?
          children.each &.flatten(map)
        else
          map[name] = self
        end
        map
      end

      # Returns string representation of the widget `#value`.
      #
      # ```
      # puts camera[:whitebalance].to_s # => "Automatic"
      # ```
      def to_s(io : IO) : Nil
        # Widgets without value (i.e. `Window`) are represented as empty string
        io << value?
      end

      # Returns the widget `#name` and `#value` (unless it has none, see
      # `#has_value?`), i.e. `#<GPhoto2::CameraWidget::Radio name="iso" value="400">`.
      def inspect(io : IO) : Nil
        # Built upfront, so that a closed widget doesn't leave the output half-written
        details =
          begin
            # Checked upfront, since the name might be cached already, while
            # widgets without value (i.e. `Window`) don't read it at all
            to_unsafe
            String.build do |str|
              str << "name=" << name.inspect
              str << ' ' << inspect_value if has_value?
            end
          rescue ClosedError
            "(closed)"
          end
        io << "#<" << self.class.name << ' ' << details << '>'
      end

      # Reading the value might fail on its own (i.e. with a libgphoto2 error),
      # which must neither be mistaken for the widget being closed, nor raised.
      private def inspect_value : String
        "value=#{value.inspect}"
      rescue ex : GPhoto2::Error
        "error=#{ex.message.inspect}"
      end

      # :ditto:
      def pretty_print(pp) : Nil
        pp.text inspect
      end

      # Compares widget with another, based on `#type`, `#name` and `#value`.
      def ==(other : self)
        return true if same?(other)

        type == other.type &&
          name == other.name &&
          value? == other.value?
      end

      # NOTE: The (writable) `#value` is left out on purpose, so that
      # the hash of a widget doesn't change along with its value.
      def hash(hasher)
        hasher = type.hash(hasher)
        hasher = name.hash(hasher)
        hasher
      end

      # Compares `#value` with given *other* using `#to_s`.
      #
      # ```
      # camera[:whitebalance] == "Automatic"
      # camera[:shutterspeed] == 0.5
      # camera[:iso] == 400
      # ```
      def ==(other)
        string = other.to_s
        # The raw value is compared too, since `#to_s` is empty for the values
        # known to represent no value (see `#value`), i.e. `"None"`
        # ameba:disable Style/RedundantSelf
        self.to_s == string || raw_value.to_s == string
      end

      # Compares `#value` with given `Symbol`, case-insensitively,
      # with underscores standing for spaces as well.
      #
      # ```
      # camera[:whitebalance] == :automatic
      # camera[:isoauto] == :auto_iso # (with the value of "Auto ISO")
      # ```
      def ==(other : Symbol)
        # See `#==` for the raw value
        # ameba:disable Style/RedundantSelf
        symbol_matches?(self.to_s, other) || symbol_matches?(raw_value.to_s, other)
      end

      # Returns `true` if `#value` matches at least one element of the collection.
      #
      # ```
      # camera[:autoexposuremode].in? %w(Manual Bulb)
      # ```
      def in?(other : Enumerable)
        other.any? { |value| self == value }
      end

      # Returns `true` if `#value` is included in the *other* `::Range`.
      #
      # Numeric ranges are compared against the numeric `#value` (or the
      # Unix timestamp of the value of `Date` widgets, see `Date#==`),
      # `Time` ranges against the `Time` value of `Date` widgets,
      # other ranges against the `#value` converted to a `String`.
      #
      # ```
      # camera[:exposurecompensation].in? -1.6..0.6
      # camera[:aperture].in? 4..7.1
      # camera[:iso].in? 100..400
      # camera[:datetime].in? 1.day.ago..Time.utc
      # ```
      def in?(other : ::Range(B, E)) : Bool forall B, E
        return false unless value = self.value

        {% if B < ::Number || E < ::Number %}
          return other.includes?(value.to_unix) if value.is_a?(::Time)

          string = value.to_s
          # Integers are compared exactly, rather than through `Float64`
          # (see `GPhoto2.number_string?`)
          if integer = string.to_i128?
            other.includes?(integer)
          else
            !!((number = string.to_f?) && other.includes?(number))
          end
        {% elsif B <= ::Time || E <= ::Time %}
          value.is_a?(::Time) && other.includes?(value)
        {% else %}
          other.includes?(value.to_s)
        {% end %}
      end

      # :nodoc:
      #
      # Returns the raw widget value, without treating any values as empty
      # (see `#value`), or `nil` for widgets without value (see `#has_value?`).
      def raw_value
        get_value if has_value?
      end

      # :nodoc:
      #
      # Sets the value of this widget to the raw value of the *other* one.
      #
      # Raises `InvalidValueError` if it's invalid for this widget (see `#value=`),
      # i.e. when the *other* one is of a different type.
      def copy_value_from(other : Base) : Nil
        self.value = other.get_value
      end

      # :nodoc:
      #
      # Returns `true` if the *other* widget differs by its value and read-only
      # flag at most, which is then enough to update this one (see
      # `#load_value_from` and `#load_readonly_from`).
      protected def same_definition?(other : Base) : Bool
        type == other.type && label == other.label
      end

      # :nodoc:
      #
      # Same as `#same_definition?`, but for the whole tree of the widgets,
      # including their order, and the sections these belong to.
      #
      # NOTE: The read-only flags of the widgets grouping the others (`Window`
      # and `Section`) are compared too, since only the grouped ones are
      # updated in place (see `Camera#config`).
      protected def same_tree?(other : Base) : Bool
        return false unless name == other.name && info == other.info && same_definition?(other)
        return false if (type.window? || type.section?) && readonly? != other.readonly?

        children, other_children = self.children, other.children
        children.size == other_children.size &&
          children.zip(other_children).all? { |child, other_child| child.same_tree?(other_child) }
      end

      # :nodoc:
      #
      # Sets the read-only flag to the one of the *other* widget,
      # as read from the camera.
      protected def load_readonly_from(other : Base) : Nil
        readonly = other.readonly?
        return if readonly == readonly?

        GPhoto2.check! \
          LibGPhoto2.gp_widget_set_readonly(self, readonly ? 1 : 0)
      end

      # :nodoc:
      #
      # Sets the value to the one of the *other* widget (of the same type),
      # as read from the camera, leaving this one without unsaved changes.
      #
      # NOTE: Copied as-is, since the values reported by the camera might
      # not be accepted by `#value=` (i.e. being infinite).
      protected def load_value_from(other : Base) : Nil
        return unless has_value?

        # Large enough for any of the values (`char *`, `float` or `int`)
        value = Pointer(Void).null
        other.get_value_ptr pointerof(value)
        load_value_ptr pointerof(value)
        self.changed = false
      end

      # Takes a pointer to the value, as filled in by `#get_value_ptr`.
      private def load_value_ptr(ptr : Void**) : Nil
        set_value_ptr ptr
      end

      # Returns `true` if the given *string* is named by the *symbol*,
      # case-insensitively, with underscores standing for spaces as well
      # (i.e. `:auto_iso` for `"Auto ISO"`), since symbols can't hold
      # these (without quoting).
      private def symbol_matches?(string : String, symbol : Symbol) : Bool
        name = symbol.to_s
        string.compare(name, case_insensitive: true).zero? ||
          string.compare(name.tr("_", " "), case_insensitive: true).zero?
      end

      protected abstract def get_value
      protected abstract def set_value(value)

      protected def get_value_ptr(ptr)
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_value(self, ptr)
      end

      # :nodoc:
      #
      # Returns `true` if the value has been changed, as tracked by
      # libgphoto2 (and used by camera drivers to pick the values to save).
      protected def changed? : Bool
        GPhoto2.check!(LibGPhoto2.gp_widget_changed(self)) != 0
      end

      # :nodoc:
      protected def changed=(changed : Bool) : Bool
        GPhoto2.check! \
          LibGPhoto2.gp_widget_set_changed(self, changed ? 1 : 0)
        changed
      end

      protected def set_value_ptr(ptr)
        GPhoto2.check! \
          LibGPhoto2.gp_widget_set_value(self, ptr)
      end

      private def free
        GPhoto2.check! \
          LibGPhoto2.gp_widget_free(self)
        self.ptr = nil
      end

      private def get_readonly
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_readonly(self, out readonly)
        readonly
      end

      private def get_type
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_type(self, out type)
        type
      end

      private def get_id
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_id(self, out id)
        id
      end

      private def get_name
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_name(self, out ptr)
        String.new ptr if ptr
      end

      private def get_label
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_label(self, out ptr)
        String.new ptr if ptr
      end

      private def get_info
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_info(self, out ptr)
        String.new ptr if ptr
      end

      private def count_children
        GPhoto2.check! \
          LibGPhoto2.gp_widget_count_children(self)
      end

      private def get_child(index)
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_child(self, index, out widget)
        CameraWidget.factory(widget, self)
      end
    end
  end
end
