# Container sandbox for GUI applications

Script uses podman to create and run applications inside a container.
Works on both X11 and Wayland sessions: the display sockets, xauth cookie
and PulseAudio are wired into the container automatically.

#### Installing

```shell script
sudo dnf copr enable zirix/Podbox
sudo dnf install podbox
```
or download and use podbox.sh

#### Examples

```shell script
# create a container with a "ContainerName" name
# run as user, no root/sudo required
podbox create ContainerName --gui --net --audio

# then run bash
podbox bash ContainerName
# (use --root option to run bash as root)

# run a command inside the container
podbox exec ContainerName Command
# (use --root option to run command as root)

# Create a desktop icon for the command inside the container
podbox desktop create ContainerName Command 'Desktop icon title'
# (use --icon for a host icon path or themed icon name,
#  or --cont_icon for an icon path inside the container)

# add (share) a host path into the container
podbox volume add ContainerName /path
```

#### Install Firefox inside a container

```shell script
podbox create firefox --gui --net --audio
podbox exec firefox --root dnf install firefox libXt dbus-glib gtk3 pulseaudio-libs -y
podbox desktop create firefox firefox 'Firefox Inside Podbox' --icon firefox

# Now you can run the browser with the desktop icon or:
podbox exec firefox firefox
```

#### Install Tor browser inside a container

```shell script
podbox create torbrowser --gui --net --audio
podbox exec torbrowser --root dnf install torbrowser-launcher libXt dbus-glib gtk3 pulseaudio-libs -y
podbox exec torbrowser torbrowser-launcher
podbox exec torbrowser --root cp -s /home/user/.local/share/torbrowser/tbb/x86_64/tor-browser_en-US/Browser/start-tor-browser /usr/bin/torbrowser
podbox read-only torbrowser on
podbox desktop create torbrowser torbrowser 'TorBrowser in PodBox' --icon torbrowser

# Now you can run the browser with the desktop icon or:
podbox exec torbrowser torbrowser
```

#### Run podman inside a container

```shell script
podbox create devbox --net --nested
podbox exec devbox --root dnf install podman -y
podbox exec devbox podman run --rm docker.io/library/alpine echo hello
# (use `podbox nested Name on` to enable it on an existing container)
```

Nested mode drops the default `/proc` masks of the box and configures podman
inside it for the constraints of a rootless container: a single-UID mapping
(images that switch to a non-root user do not work), sharing the box network
and UTS namespaces (no per-container ports), and no cgroups (no resource
limits). Podman prints a warning about missing sub-id ranges on every command;
that is expected.

A nested box also runs the podman API service, started on demand whenever the
box is entered. `DOCKER_HOST` inside the box points at its socket, so the
docker CLI (podman-docker), docker-compose and IDE Docker integrations work
against it. Published ports are ignored there: nested containers share the box
network, so reach services on their own ports and publish them on the box with
`podbox port add` if the host needs them.

#### Session bus inside a GUI container

```shell script
podbox exec firefox --root dnf install dbus-daemon -y
```

#### Filtered host session bus for a GUI container

```shell script
sudo dnf install xdg-dbus-proxy
podbox dbus firefox filtered
podbox dbus-name add firefox own 'org.mozilla.firefox.*'
podbox dbus-name add firefox talk org.freedesktop.portal.Desktop
podbox dbus-name rm firefox talk org.freedesktop.portal.Desktop
podbox dbus firefox private
```

#### Log the filtered session bus of a GUI container

```shell script
PODBOX_DBUS_LOG=/tmp/podbox-dbus.log podbox exec firefox firefox
```

#### SELinux confinement for a GUI container

```shell script
sudo semodule -i /usr/share/podbox/podbox_gui.cil
podbox security firefox strict
```

#### Remove the SELinux confinement

```shell script
podbox security firefox off
sudo semodule -r podbox_gui
```

#### Allow user namespaces and mounts inside a container

```shell script
podbox namespaces steam on
```

#### Usage

```
Usage: 
  podbox command
Available Commands:
  create Name [OPTIONS]                   Create a new container
    Available Options:
      --gui                                 Add X11 permission to run programs with a GUI
      --ipc                                 Share the host IPC namespace (only needed by legacy X11 apps using SysV-shm MIT-SHM)
      --audio                               Add PulseAudio permission to play audio
      --net                                 Add network permission
      --security on|off|strict|unconfined   SELinux for the container: podman default, none (default for GUI and audio), the podbox_gui module, none and no seccomp
      --map-user                            Map the host user to the guest user
      --nested                              Allow running rootless podman inside the container
      --dbus private|filtered|off           Session bus of a GUI container: its own bus, the host bus through xdg-dbus-proxy, none (default: private)
      --namespaces                          Allow creating user namespaces and mounts inside the container
      --volume /host/path[:/cont/path]      Mount a path into the container
      --port port:port/tcp                  Publish a container port to the host
  bash Name [--root]                      Run a shell inside the container
  exec Name command                       Run a command inside the container
  remove Name                             Remove the container
  volume add Name /host/path [OPTIONS]    Add a volume to the container
    Available Options:
      --to [/container/path]                Set the container path
      --type ro|rsync                       Mount type
  volume rm Name /host/path               Remove a volume from the container
  read-only Name on|off                   Set the container as read-only. All changes in the container's file system will be cleared on stop
  net Name on|off|host|admin              Add/Remove network permission
  ipc Name on|off                         Share the host IPC namespace on/off (only needed by legacy X11 apps using SysV-shm MIT-SHM)
  audio Name on|off                       Add/Remove PulseAudio permission to play audio
  gui Name on|off                         Add/Remove X11 permission to run programs with a GUI
  security Name on|off|strict|unconfined  SELinux for the container: podman default, none (default for GUI and audio), the podbox_gui module, none and no seccomp
  map-user Name on|off                    Map/Unmap the host user to the guest user
  nested Name on|off                      Allow/Disallow running rootless podman inside the container
  dbus Name private|filtered|off          Session bus of a GUI container: its own bus, the host bus through xdg-dbus-proxy, none
  dbus-name add Name talk|own bus.name    Allow the container to call or own a name on the filtered host bus
  dbus-name rm Name talk|own bus.name     Remove an allowed bus name
  namespaces Name on|off                  Allow/Disallow creating user namespaces and mounts inside the container (bubblewrap, browser sandboxes)
  desktop create Name AppCmd AppName      Create a desktop entry for a container program
    Available Options:
      --icon /path/to/icon                  Set an icon for the desktop entry
      --cont_icon /path/to/icon             Set an icon from the container for the desktop entry
      --categories Category1;Category2      Set categories for the desktop entry
      --wmclass WMClass                     Set StartupWMClass for the desktop entry
  desktop rm Name AppCmd                  Remove a desktop entry
  port add Name port:port/tcp             Publish a port to the host and other containers
  port rm Name port[:port/tcp]            Remove a published port
  install tar Name Url AppName [OPTIONS]  Download a tar archive and unpack it into /opt inside the container
    Available Options:
      --strip                               Strip the top-level directory from the archive
      --bin path/in/app                     Symlink a binary from the app directory into /usr/bin
```
