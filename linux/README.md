# MasterChain for Linux

Rust + egui, runs as a JACK client on PipeWire (pipewire-jack).

While running, MasterChain adds a virtual output **“MasterChain Input”** and makes it the
default output, so every application plays to it. Its monitor feeds MasterChain, which runs
each pair's effect chain and plays to the selected interface's outputs. Quitting gives the
default output back.

Scenes (`~/.local/share/masterchain/scenes`) and chains (`…/chains`) use the same files as
the macOS app. Effects that don't exist on Linux (Audio Units, JSFX for now) are kept in the
files and pass audio through.

## Background and windows

MasterChain runs as a background service (`masterchain daemon`, or the systemd user unit in
`masterchain.service`); the sound doesn't depend on any window. Windows open on demand and
can be closed again:

    masterchain                 main window (starts the service if needed)
    masterchain rack 3/4        all effects of output 3/4 side by side
    masterchain fx 3/4 2        the second effect of 3/4 in its own window
    masterchain scene Live      masterchain chain 3/4 Vocal      masterchain bypass 3/4
    masterchain status | start | stop | quit | list scenes|chains|devices|outputs

From the main window, racks and effects open as further windows too.

## Build

    sudo apt install libjack-jackd2-dev pipewire-jack pulseaudio-utils   # Debian/Ubuntu
    cargo install --path app      # → ~/.cargo/bin/masterchain

Engine test against a running JACK server: `cargo test -p masterchain -- --ignored`.
