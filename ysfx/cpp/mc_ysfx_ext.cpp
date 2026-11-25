// MasterChain's additions to ysfx (kept out of the ysfx submodule, which is upstream's code).

#include "ysfx.hpp"
#include "WDL/eel2/ns-eel.h"

extern "C" {

// Sets the plugin's `gfx_ext_flags` for the following @gfx runs, as REAPER does: 1 while the
// graphics are shown embedded in a small place (track and mixer panels), 0 in a window.
// Plugins that support it draw a compact view then. Main thread (where @gfx runs).
void mc_ysfx_gfx_set_ext_flags(ysfx_t *fx, uint32_t flags)
{
    if (!fx || !fx->vm)
        return;
    if (EEL_F *var = NSEEL_VM_regvar(fx->vm.get(), "gfx_ext_flags"))
        *var = (EEL_F)flags;
}

}
