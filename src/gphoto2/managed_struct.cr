require "./struct"

module GPhoto2
  # Wraps a libgphoto2 struct of type `T`, held in the memory managed
  # by the GC (rather than by libgphoto2), and so freed along with
  # the wrapper.
  #
  # See also: `Struct`
  module ManagedStruct(T)
    include Struct(T)

    # Returns the pointer to the wrapped value, allocating it if not set.
    getter ptr : T* { Pointer(T).malloc }

    # Copies the value pointed to by *ptr* (if given) into memory
    # managed by the GC, so it's independent of the original one.
    def initialize(ptr : T*? = nil)
      self.ptr = ptr
    end

    protected def ptr=(ptr) : T*?
      # Debug.log ptr, backtrace_offset: 1
      if ptr
        self.ptr.copy_from(ptr, 1)
      else
        @ptr = ptr
      end
    end
  end
end
