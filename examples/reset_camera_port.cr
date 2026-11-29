require "../src/gphoto2"

# Reset port on first found camera

GPhoto2::Camera.first do |camera|
  puts "Resetting %s on port %s" % {
    camera.model.colorize(:green),
    camera.port.colorize(:blue),
  }
  # The connection to the camera is closed first, see `Camera#with_port`
  camera.with_port(&.reset)
end
