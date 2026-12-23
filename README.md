# Zinc

This repository is a joke until it isn't.

My goal with this project is to better understand modern Linux desktop environments and all the complex systems they interact with.
I will use AI to plan, and maybe write tests. And I will probably succumb at some point and have it slop out some code. However, I will try my best to understand every line of code produced, and to write as much as possible by hand.

## Road Map (AI Generated for now)

## Road Map (AI Generated for now)

| Order | Wave     | Project                                 | Difficulty | Pure-Zig Rewrite Of                         |
| :---: | :------- | :-------------------------------------- | :--------: | :------------------------------------------ |
| 01    | Wave 1   | zcore (Event Loop & XDG Specs)          | 2/10       | glib event loop, XDG basedir/desktop parsers |
| 02    | Wave 1   | zwayland-wire (Wayland Scanner & Wire)  | 4/10       | libwayland-client, libwayland-server        |
| 03    | Wave 1   | zdbus (D-Bus Wire Protocol)             | 5/10       | libdbus, sd-bus                             |
| 04    | Wave 1   | zinput (Hotplug & Input Stack)          | 7/10       | libudev, libevdev, libinput                 |
| 05    | Wave 1   | zxkb (Keymap Compiler & State)          | 8/10       | libxkbcommon                                |
| 06    | Wave 2   | zimage (Image & SVG Rasterizer)         | 5/10       | libpng, libjpeg, librsvg / PlutoSVG         |
| 07    | Wave 2   | zcanvas (2D SIMD & GPU Renderer)        | 6/10       | Pixman, Cairo                               |
| 08    | Wave 2   | zfont (TTF Parser & Glyph Atlas)        | 7/10       | Fontconfig, FreeType                        |
| 09    | Wave 2   | zdrm (Kernel DRM/KMS & Buffers)         | 8/10       | libdrm, wlroots DRM backend                 |
| 10    | Wave 3   | zsettingsd (Config & Hardware Daemon)   | 4/10       | dconf, gnome-settings-daemon                |
| 11    | Wave 3   | zmedia (PipeWire Native Client)         | 7/10       | libpipewire SPA wire protocol               |
| 12    | Wave 3   | zui (Widget Toolkit & AT-SPI2 A11y)     | 8/10       | GTK4, Qt, libatk-bridge                     |
| 13    | Wave 3   | zcomp (Wayland Compositor & WM)         | 9/10       | wlroots, Mutter, KWin                       |
| 14    | Wave 4   | znotifyd (Notification Daemon)          | 3/10       | mako, dunst                                 |
| 15    | Wave 4   | zauthd (Polkit Agent & Keyring)         | 6/10       | polkit-gnome, gnome-keyring                 |
| 16    | Wave 4   | zlogin (Display & Session Manager)      | 6/10       | GDM / SDDM, libpam glue                     |
| 17    | Wave 4   | zshell (Panels, Launcher & Lock Screen) | 6/10       | gnome-shell, plasmashell                    |
| 18    | Wave 4   | zportal (XDG Desktop Portal Backend)    | 7/10       | xdg-desktop-portal-wlr / -gtk               |
| 19    | Wave 5   | zshot & ztop (Screenshot & Monitor)     | 3/10       | grim + slurp, gnome-system-monitor          |
| 20    | Wave 5   | zcontrol (System Settings GUI)          | 5/10       | gnome-control-center                        |
| 21    | Wave 5   | zfiles (File Manager & Automounter)     | 7/10       | Nautilus / Dolphin, GVfs basics             |
| 22    | Wave 5   | zterm (Terminal Emulator)               | 7/10       | libvte, libghostty-vt                       |
| 23    | Wave 5   | zime (Input Method Framework)           | 8/10       | IBus / Fcitx5 UI & protocol glue            |
| 24    | Wave 5   | zshaper (OpenType Shaper & BiDi)        | 10/10      | HarfBuzz, FriBidi                           |
| 25    | Optional | zxwayland (Pure-Zig X11 Bridge)         | 10/10      | Xwayland C binary                           |

## Wave1: Zero-Dependency Wire Protocols & OS Plumbing

None of these projects depend on graphics or on each other. Every item here is a pure-Zig tax for refusing standard Linux C libraries.

01. zcore: Event Loop & XDG Base Specs (Difficulty: 2/10)
Stubbornness Tax: Replaces glib utilities and C desktop-entry parsers.
Boundary: Wraps Linux epoll (or io_uring), timerfd, signalfd, and inotify into a single-threaded async loop; parses XDG base directories, .desktop application entries, MIME association tables (mimeapps.list), and TOML/INI config files. Stops short of IPC protocols.
Final Outcome: A library and CLI tool that lists installed GUI applications, resolves which binary opens a .pdf file, and logs live file-change events when a config file is edited.

2. zwayland-wire: Wayland XML Scanner & Wire Transport (Difficulty: 4/10)
Stubbornness Tax: Replaces libwayland-client, libwayland-server, and wayland-scanner.
Boundary: A build.zig step that parses Wayland XML protocol definitions into type-safe Zig interfaces, paired with a Unix domain socket ring buffer that marshals 32-bit wire messages, manages object ID maps, and passes memfd / DMA-BUF file descriptors via SCM_RIGHTS ancillary messages.
Final Outcome: A zero-libc Zig binary that connects to an existing compositor (like Sway), allocates a shared-memory buffer, and opens a colored square window without linking libwayland.
3. zdbus: Pure-Zig D-Bus Wire Implementation (Difficulty: 5/10)
Stubbornness Tax: Replaces libdbus and sd-bus.
Boundary: Implements the D-Bus binary marshaling alignment rules, EXTERNAL SASL authentication over /run/dbus/system_bus_socket and the user session bus, type-signature validation via Zig comptime, async method calls, signal subscriptions, and XML introspection generation.
Final Outcome: A zbusctl CLI utility written in pure Zig that introspects org.freedesktop.UPower and streams live battery charge events.
4. zinput: Netlink Hotplug & Evdev Input Stack (Difficulty: 7/10)
Stubbornness Tax: Replaces libudev, libevdev, and libinput. Touchpad gesture math and hardware quirk handling account for most of the difficulty.
Boundary: Opens kernel AF_NETLINK (KOBJECT_UEVENT) sockets to detect device hotplugging and reads raw input_event structs from /dev/input/event*. Implements pointer acceleration curves, touchpad hysteresis, palm rejection, tap-to-click, kinetic two-finger scrolling, and multi-touch pinch gestures.
Final Outcome: A TTY diagnostic tool that tracks raw touchpad contact points and prints normalized cursor coordinates and gesture events matching laptop hardware feel.
5. zxkb: XKB Keymap Compiler & State Machine (Difficulty: 8/10)
Stubbornness Tax: Replaces libxkbcommon. The XKB text grammar dates back to X11 and is notorious for recursive includes and edge cases.
Boundary: Parses /usr/share/X11/xkb rules, keycodes, types, compatibility maps, and symbol files; compiles them into a compact lookup table; tracks latched/locked modifiers (Shift, CapsLock, AltGr), multi-layout groups, and ~/.XCompose dead-key sequences.
Final Outcome: A library that consumes raw Linux scancodes from zinput and emits accurate keysyms and UTF-8 strings across US, German, and dead-key international layouts.

## Wave2: Rendering Primitives, Basic Fonts & Kernel Display

These four projects depend only on ## Wave1 and OS interfaces, and can be built in any parallel or sequential order. Splitting basic TrueType rendering (zfont) from complex script shaping (zshaper in ## Wave5) lets you build a working UI without stalling for a year on OpenType layout tables.

01. zimage: Image & SVG Icon Rasterizer (Difficulty: 5/10)
Stubbornness Tax: Replaces libpng, libjpeg-turbo, and librsvg / PlutoSVG.
Boundary: Decodes PNG, JPEG, and WebP bitmaps for wallpapers/thumbnails, implements the Freedesktop Icon Theme directory lookup spec, and rasterizes symbolic/color SVG paths, gradients, and strokes into premultiplied RGBA buffers.
Final Outcome: An icon-resolver CLI that takes a semantic name like audio-volume-high-symbolic at 32px, parses the SVG, and saves an anti-aliased bitmap.
02. zcanvas: 2D Vector & Scene-Graph Renderer (Difficulty: 6/10)
Stubbornness Tax: Replaces Pixman and Cairo.
Boundary: A retained scene graph with dirty-rectangle damage tracking supporting two backends: a SIMD (@Vector) CPU rasterizer and a Vulkan (or OpenGL ES) shader pipeline. Handles rounded rectangles, borders, Gaussian box shadows, scissor clipping, affine transforms, and Porter-Duff alpha blending.
Final Outcome: A test client using zwayland-wire that renders 500 animated, overlapping translucent panels at 120 FPS while only redrawing damaged screen regions.
03. zfont: TrueType Parser & Glyph Atlas (Difficulty: 7/10)
Stubbornness Tax: Replaces Fontconfig and FreeType.
Boundary: Scans /usr/share/fonts to match font families/weights (including multi-font fallback chains, since a single OpenType file holds at most 65,535 glyphs); parses TrueType/OpenType cmap, head, hmtx, kern, and glyf/CFF tables; rasterizes quadratic/cubic Bezier outlines with subpixel or grayscale anti-aliasing; and packs glyphs into a dynamic rectangle atlas. Defers complex ligatures and RTL scripts to ## Wave5.
Final Outcome: A standalone demo that loads system sans-serif and monospace .ttf files and renders crisp multi-size Latin and Cyrillic paragraphs onto zcanvas.
04. zdrm: Kernel DRM/KMS & Buffer Manager (Difficulty: 8/10)
Stubbornness Tax: Replaces libdrm and wlroots DRM backend.
Boundary: Executes direct Linux ioctl calls against /dev/dri/card* for atomic Kernel Mode Setting (CRTCs, connectors, primary/cursor planes), parses raw monitor EDID blocks for resolutions/refresh rates, manages VRR/page-flip events, and allocates scanout-capable DMA-BUF / dumb buffers.
Final Outcome: A bare-metal program run from a Linux TTY that enumerates dual monitors, sets their native refresh rates via atomic KMS commits, and animates a tear-free hardware cursor plane.

## Wave3: Core Engines (Settings, Media, Toolkit, Compositor)

Each project here consumes Waves 1 and 2, and none of the four depend on each other. Notably, zui is tested as a client inside an existing compositor, while zcomp is tested using existing Wayland clients.

 1. zsettingsd: Settings Registry & Hardware Control Daemon (Difficulty: 4/10)
Boundary: Headless background daemon exposing a typed key-value config tree over zdbus (persisted atomically to disk), while controlling /sys/class/backlight brightness, UPower battery thresholds, systemd-logind lid-switch/idle inhibit locks, and MPRIS media player routing.
Final Outcome: Changing a theme key via zbusctl broadcasts live D-Bus change signals to listeners, and closing a laptop lid triggers suspend via logind.
 2. zmedia: Pure-Zig PipeWire Native Client (Difficulty: 7/10)
Stubbornness Tax: Replaces libpipewire.
Boundary: Speaks PipeWire's native Unix socket protocol and serializes/deserializes binary SPA (Simple Plugin API) pods. Enumerates audio/video nodes, controls sink/source volumes and mute states, and negotiates shared DMA-BUF/memfd video frames for screen recording. Does not process DSP audio graphs itself.
Final Outcome: A pure-Zig CLI mixer and library that adjusts per-application audio volume and captures a live webcam or PipeWire video stream into memory.
 3. zui: Native GUI Toolkit & AT-SPI2 Accessibility Bridge (Difficulty: 8/10)
Stubbornness Tax: Replaces GTK4 / Qt.
Boundary: Client-side widget framework built on zwayland-wire, zcanvas, zfont, zimage, and zxkb. Provides flexbox/grid layout, text inputs, virtualized scroll lists, popovers, clipboard/drag-and-drop integration, fractional HiDPI scaling, live theme hot-reloading from zsettingsd, and an AT-SPI2 semantic tree over zdbus for screen readers.
Final Outcome: A kitchen-sink widget gallery app with full keyboard tab navigation, smooth 150% fractional scaling, and working spoken feedback in the Orca screen reader.
 4. zcomp: Wayland Display Server & Window Manager (Difficulty: 9/10)
Stubbornness Tax: Replaces wlroots, Mutter, or KWin.
Boundary: Unifies zwayland-wire, zinput, zxkb, zdrm, and zcanvas into a Wayland compositor. Implements core Wayland protocols (wl_compositor, wl_shm, linux-dmabuf, xdg-shell, xdg-decoration, wp-fractional-scale, wl_data_device copy/paste, wlr-layer-shell, ext-session-lock-v1, screencopy), damage-tracked GPU/SIMD compositing, multi-monitor layout, workspaces, tiling/floating window management, and optional external Xwayland process spawning.
Final Outcome: Launching zcomp from a TTY brings up a working graphical session capable of running Firefox, Blender, and zui apps across mixed-DPI monitors with working copy-paste, window snapping,
