require "./base"

module GPhoto2
  class CameraWidget
    # Represents a numeric setting, with values taken from a range
    # (see `#range`), in increments of `#step`.
    class Range < Base
      # Maximum number of choices returned by `#choices`.
      MAX_CHOICES = 1_000_000

      private CHOICES_EPSILON = 1e-4

      # `Float32::MAX` as an integer (which it is), so that the other numbers
      # (i.e. `BigDecimal`) can be compared with it exactly.
      private FLOAT32_MAX_INTEGER = Float32::MAX.to_u128

      # Relative tolerance for floating-point roundoff, way below `CHOICES_EPSILON`.
      private ROUNDOFF_EPSILON = 1e-9

      # Returns the range of the widget.
      def range : ::Range(Float32, Float32)
        min, max, _ = get_range
        min..max
      end

      # Returns the increment of the widget.
      def step : Float32
        _, _, inc = get_range
        inc
      end

      # Returns the list of choices of the widget.
      #
      # NOTE: When the widget reports no (or negative, or NaN) increment,
      # the range is considered continuous and only its bounds are returned.
      #
      # Raises `TooManyChoicesError` if the range has more than `MAX_CHOICES`
      # choices (i.e. generic 32-bit ranges), use `#range` and `#step` instead.
      def choices : Array(Float32)
        min, max, inc = get_range

        # NOTE: Negated, so that NaN values (failing every comparison)
        # are covered as well, instead of failing further down
        unless inc > 0 && min < max
          return min == max ? [min] : [min, max]
        end

        # Computing each choice from its index (instead of accumulating
        # the increment) avoids floating-point drift. Values are widened
        # through their shortest decimal representation, so that e.g.
        # `0.3_f32` becomes `0.3` instead of `0.30000001192...`.
        min, max, inc = {min, max, inc}.map(&.to_s.to_f64)
        count = ((max - min) / inc + CHOICES_EPSILON).floor

        # The tolerance must not push the last choice over the maximum,
        # while a roundoff error must not drop it (see below)
        overshoot = (min + count * inc) - max
        count -= 1 if overshoot > inc * ROUNDOFF_EPSILON

        if count >= MAX_CHOICES
          raise TooManyChoicesError.new(name)
        end

        Array(Float32).new(count.to_i + 1) do |i|
          # Clamped, so that the roundoff error doesn't exceed the maximum,
          # i.e. `-0.3 + 3 * 0.1` gives `5.55e-17` instead of `0.0`
          Math.min(min + i * inc, max).to_f32
        end
      end

      # Compares the `#value` with the given number numerically, instead
      # of using `#to_s` (which would give i.e. `"3.0"` for `3`).
      #
      # NOTE: The value is held as a C `float`, so the number is compared
      # as such too, i.e. the way it's rounded when set (see `#value=`).
      #
      # ```
      # camera[:exposurecompensation] == 0
      # ```
      def ==(other : Int) : Bool
        # Integers out of the `Float32` range can't be set (see `#value=`)
        int_in_range?(other) && get_value == other.to_f32
      end

      # :ditto:
      def ==(other : Float) : Bool
        # Numbers out of the `Float32` range can't be set (see `#value=`), so
        # these never equal the value, including the ones which would be
        # rounded to `Float32::MAX` (rather than becoming infinite)
        if -Float32::MAX <= other <= Float32::MAX
          return get_value == other.to_f32!
        end
        false
      end

      # :ditto:
      def ==(other : Number) : Bool
        # Checked against the bounds exactly, before converting them, since
        # converting (i.e. a `BigDecimal`) might round them to `Float32::MAX`
        return false unless other.abs <= FLOAT32_MAX_INTEGER

        # Compared as floats are, i.e. the way these are rounded when set
        self == other.to_f64
      end

      # Compares the `#value` with the number given as a string (as accepted
      # by `#value=`) numerically, or with `#to_s` if it's not a number.
      #
      # ```
      # camera[:exposurecompensation] == "0.30"
      # ```
      def ==(other : String) : Bool
        # Parsed the same way as by `#value=`, so that i.e. `"3.40282347e38"`
        # (rounded to `Float32::MAX` when set) still equals the value
        (number = other.to_f32?) ? self == number : super
      end

      protected def same_definition?(other : Base) : Bool
        # NaN bounds or increments (see `#choices`) never equal themselves
        super && other.is_a?(Range) &&
          get_range.zip(other.get_range).all? { |a, b| a == b || (a.nan? && b.nan?) }
      end

      protected def get_value
        value = uninitialized LibC::Float
        get_value_ptr pointerof(value)
        value.to_f32
      end

      protected def set_value(value)
        case value
        when Float
          # libgphoto2 stores the value as a C `float`
          unless value.finite? && value.abs <= Float32::MAX
            raise InvalidValueError.new("Invalid value: #{value}")
          end
          float = LibC::Float.new(value)
          set_value_ptr pointerof(float)
        when Int
          # Rounded the same way as compared (see `#==`), while the ones
          # out of the `Float32` range are rejected, like the floats above
          raise InvalidValueError.new("Invalid value: #{value}") unless int_in_range?(value)
          set_value value.to_f32
        when String
          set_value value.to_f32
        else
          raise InvalidValueError.new \
            "Invalid value type, expected Float | Int | String, got #{value.class}"
        end
      end

      # Returns `true` if *int* is within the `Float32` range, as required
      # by `#value=`.
      #
      # NOTE: Checked exactly, rather than relying on `#to_f32` raising,
      # since it rounds some of the integers (i.e. `BigInt`, unlike the
      # fixed-size ones) slightly out of the range to `Float32::MAX`.
      private def int_in_range?(int : Int) : Bool
        # Negated without overflowing (i.e. for `Int32::MIN`), subtracted from
        # the zero of its own type, since unsigned integers can't be negated
        int.negative? ? int.class.zero - (int + 1) < FLOAT32_MAX_INTEGER : int <= FLOAT32_MAX_INTEGER
      end

      protected def get_range
        GPhoto2.check! \
          LibGPhoto2.gp_widget_get_range(self, out min, out max, out inc)
        {min.to_f32, max.to_f32, inc.to_f32}
      end
    end
  end
end
