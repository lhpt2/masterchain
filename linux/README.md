# MasterChain for Linux

Rust + egui, runs as a JACK client on PipeWire (pipewire-jack).

While running, MasterChain adds a virtual output **“MasterChain Input”** and makes it the
default output, so every application plays to it. Its monitor feeds MasterChain, which runs
each pair's effect chain and plays to the selected interface's outputs. Quitting gives the
default output back.

Scenes (`~/.local/share/masterchain/scenes`) and chains (`…/chains`) use the same files as
the macOS app. Effects that don't exist on Linux (Audio Units, JSFX for now) are kept in the
files and pass audio through.

## Build

    sudo apt install libjack-jackd2-dev pipewire-jack pulseaudio-utils   # Debian/Ubuntu
    cargo run --release -p masterchain

Engine test against a running JACK server: `cargo test -p masterchain -- --ignored`.
