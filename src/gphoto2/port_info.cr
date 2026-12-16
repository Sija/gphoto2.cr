require "./struct"

module GPhoto2
  # Represents information about a port (i.e. its `#path` and `#type`).
  class PortInfo
    include GPhoto2::Struct(LibGPhoto2Port::GPPortInfo)

    # The object owning the memory pointed to by `#ptr`
    # (i.e. `PortInfoList` or `Port`), kept around so that
    # it's not garbage-collected (and freed) while in use.
    @owner : PortInfoList | Port?

    # Wraps the given *ptr*, keeping its *owner* from being garbage-collected.
    def initialize(ptr : LibGPhoto2Port::GPPortInfo*, @owner : PortInfoList | Port? = nil)
      super(ptr)
    end

    # Returns info of the given *port* (i.e. `"usb:001,005"`).
    #
    # Raises `GPhoto2::Error` if the port isn't found, or `InvalidValueError`
    # if *port* contains a null byte (see `PortInfoList#lookup_path`).
    def self.find(port : String) : self
      port_info_list = PortInfoList.new
      port_info_list[port]
    end

    # Returns the name of the port, or an empty string if not set
    # (i.e. for a `Port` without any `PortInfo` assigned).
    def name : String
      get_name || ""
    end

    # Returns the path of the port, or an empty string if not set
    # (i.e. for a `Port` without any `PortInfo` assigned).
    def path : String
      get_path || ""
    end

    # Returns the type of the port.
    def type : Port::Type
      get_type
    end

    private def get_name
      GPhoto2.check! \
        LibGPhoto2Port.gp_port_info_get_name(self, out ptr)
      String.new ptr if ptr
    end

    private def get_path
      GPhoto2.check! \
        LibGPhoto2Port.gp_port_info_get_path(self, out ptr)
      String.new ptr if ptr
    end

    private def get_type
      GPhoto2.check! \
        LibGPhoto2Port.gp_port_info_get_type(self, out type)
      type
    end
  end
end
