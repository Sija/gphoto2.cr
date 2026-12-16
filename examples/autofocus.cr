require "../src/gphoto2"

# Capture an image only after successfully autofocusing.
#
# Typically, if the camera fails to autofocus, updating the `autofocusdrive`
# key will throw an "Unspecified error (-1)". This catches the exception and
# continues to autofocus until it is successful, re-raising any other error
# (i.e. a disconnected camera), which retrying wouldn't help with.

GPhoto2::Camera.first do |camera|
  loop do
    begin
      camera.update(autofocusdrive: true)
    rescue ex : GPhoto2::Error
      raise ex unless ex.result.error?
      puts "autofocus failed... retrying"
      camera.reload
      next
    end
    camera.update(autofocusdrive: false)
    break
  end
  camera.capture
end
