require "../error"

module GPhoto2
  class Context
    # Raised when a libgphoto2 call fails, carrying the (more detailed)
    # error message reported through the context, rather than the generic
    # one of the error code (see `Context#check!`).
    class Error < GPhoto2::Error
      # Creates an error with the *message* reported by libgphoto2
      # (see `Context#check!`), keeping the generic error as its *cause*.
      def initialize(@message : String?, @result : Result, @cause : GPhoto2::Error)
      end
    end
  end
end
