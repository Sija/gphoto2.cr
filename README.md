# gphoto2.cr [![CI](https://github.com/Sija/gphoto2.cr/actions/workflows/ci.yml/badge.svg)](https://github.com/Sija/gphoto2.cr/actions/workflows/ci.yml) [![Releases](https://img.shields.io/github/release/Sija/gphoto2.cr.svg)](https://github.com/Sija/gphoto2.cr/releases) [![License](https://img.shields.io/github/license/Sija/gphoto2.cr.svg)](https://github.com/Sija/gphoto2.cr/blob/master/LICENSE)

**gphoto2.cr** provides an FFI for common functions in [libgphoto2][libgphoto2].
It also includes a facade to interact with the library in a more idiomatic Crystal way.

## Goals

- Providing a feature parity with [libgphoto2][libgphoto2] library
- Clean and readable code ✨
- Rock-solid stability 🪨
- High performance 🚀

## Features

- Multiple cameras support
- Camera detection
- Camera identification
- Camera ability detection
- Camera connection reloading

### Camera-supported

- Image capture
- Live-view
- Configuration (r/w)
- Filesystem access (r/w)
- Storage information

## Installation

### Prerequisites

- Crystal: `~> 1.19`
- libgphoto2: `>= 2.5.11`
- libgphoto2_port: `>= 0.12.0`

To install the latest libgphoto2, you can use `homebrew` or `apt-get`, depending on the platform:

#### macOS

```console
$ brew install libgphoto2
```

#### Debian/Ubuntu

```console
$ apt-get install libgphoto2-6 libgphoto2-dev libgphoto2-port12
```

### Shard

Add this to your application's `shard.yml`:

```yaml
dependencies:
  gphoto2:
    github: Sija/gphoto2.cr
```

## Usage

```crystal
require "gphoto2"

# list available cameras
cameras = GPhoto2::Camera.all
# => [#<GPhoto2::Camera>, ...]

# list found cameras by model and port path
cameras.map { |c| [c.model, c.port] }
# => [["Nikon DSC D5100 (PTP mode)", "usb:250,006"], ...]

# use the first camera
camera = cameras.first

# ...or more conveniently
camera = GPhoto2::Camera.first

# search by model name
camera = GPhoto2::Camera.where(model: /nikon/i).first

# the above examples require the camera be manually closed when done
camera.close

# pass a block to automatically close the camera
GPhoto2::Camera.first do |camera|
  # ...
end

# ...or use `#autorelease` on any `Camera` instance
camera.autorelease do
  # ...
end

# check camera abilities (see `GPhoto2::Camera::Operation`)
camera.can? :capture_image
# => true

# list camera configuration names
camera.config.keys
# => ["autofocusdrive", "manualfocusdrive", "controlmode", ...]

# read the current configuration value of an option
camera[:expprogram].value
# => "M"
camera[:whitebalance].value
# => "Automatic"

# compare the current configuration value
camera[:whitebalance] == "Automatic"
camera[:whitebalance] == :automatic
# => true

# list valid choices of a configuration option
camera[:whitebalance].as_radio.choices
# => ["Automatic", "Daylight", "Fluorescent", "Tungsten", ...]

# read the current value of a single option from the camera itself, leaving
# the configuration read already (and its unsaved changes) as-is
camera.read_config(:whitebalance, &.value)
# => "Automatic"

# check if the configuration has changed
camera.dirty?
# => false

# change camera configuration
camera["iso"] = 800
camera["f-number"] = "f/4.5"
camera["shutterspeed2"] = "1/30"

# set radio widget value to first matching option
camera[:imageformat] = /Medium(.+?)JPEG/i

# check if the configuration has changed
camera.dirty?
# => true

# apply the new configuration to the device
camera.save

# alternatively, update the camera configuration in one go
camera.update({ iso: 200, shutterspeed2: "1/60", "f-number": "f/1.8" })

# configuration is read once, reload it to notice the changes made on the camera
# itself (i.e. using its dials), discarding the unsaved ones
camera.reload

# ...or reload just a single setting
camera.reload(:iso)

# ...do all of above while preserving camera original configuration
camera.preserving_config do
  # ...
end

# take a photo
file = camera.capture

# ...and save it to the current working directory
file.save

# ...or to a specific pathname
file.save("/tmp/out.jpg")

# list camera storages (i.e. memory cards)
camera.storage_info.map { |storage| {storage.base_dir, storage.free_kbytes} }
# => [{"/store_00010001", 13842432}, ...]

# traverse the camera filesystem
folder = camera/"store_00010001/DCIM/100D5100"

# generate a zip file
folder.to_zip_file # => #<File:/tmp/camera.fs-[...].zip (closed)>

# list files
files = folder.files
folder.files.map(&.name)
# => ["DSC_0001.JPG", "DSC_0002.JPG", ...]

# copy a file from the camera
file = files.first
file.save

# ...or read just a part of it (i.e. the first 2 bytes)
file.read(0, 2) # => Bytes[255, 216]

# ...or write just a part of it (i.e. skipping its first 1 KiB)
file.write_to(STDOUT, 1024)

# ...and then delete it from the camera
file.delete
```

More examples can be found in [`examples/`][examples]. Documentation can be generated using `crystal doc` task or [browsed online][docs].

[libgphoto2]: https://github.com/gphoto/libgphoto2
[examples]: https://github.com/Sija/gphoto2.cr/tree/master/examples
[docs]: https://sija.github.io/gphoto2.cr

## Development

Enable debug mode by passing `DEBUG=1` env variable:

```console
DEBUG=1 crystal examples/list_cameras.cr
```

Run specs with:

```console
crystal spec
```

## Contributing

1. Fork it (<https://github.com/Sija/gphoto2.cr/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Thanks! 🎉

- The [gphoto2](http://www.gphoto.org) developers for building such an awesome tool
- [@zaeleus](https://github.com/zaeleus) for the [ffi-gphoto2](https://github.com/zaeleus/ffi-gphoto2) gem, on which this library is heavily inspired

## Contributors

- [@Sija](https://github.com/Sija) Sijawusz Pur Rahnama - creator, maintainer
