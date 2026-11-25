# MasterChain's changes to ysfx

`ThirdParty/ysfx` is upstream's code (git submodule) and stays unchanged. What MasterChain
needs beyond it lives in `ysfx/cpp/` and is compiled by `ysfx/build.rs`; the patches here are
the same features written for ysfx itself, to offer upstream.

| Feature | In MasterChain | Patch for ysfx |
| --- | --- | --- |
| `gfx_ext_flags` (REAPER: `& 1` while the plugin's graphics are shown embedded in the track or mixer panel; plugins may draw a compact view then) | `cpp/mc_ysfx_ext.cpp`: `mc_ysfx_gfx_set_ext_flags()` sets the variable in the plugin's VM before `@gfx` runs | `0001-gfx_ext_flags.patch`: the variable as one of ysfx's own (reset like `gfx_ext_retina`), set from the new `ysfx_gfx_set_ext_flags()` in `ysfx_gfx_prepare` |

Once ysfx has a feature, its addition here goes: call ysfx's function instead and drop the file
from `cpp/`.

Upstream is [JoepVanlier/ysfx](https://github.com/JoepVanlier/ysfx) (the maintained fork of
jpcima/ysfx; outside pull requests get merged there). The patches apply to the commit the
submodule points at (5c3452f, master as of 2026-11).
