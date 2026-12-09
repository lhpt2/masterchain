// MasterChain's additions to ysfx (kept out of the ysfx submodule, which is upstream's code).

#include "ysfx.hpp"
#include "WDL/eel2/ns-eel.h"
#include "ysfx_api_file.hpp"
#include <cmath>
#include <mutex>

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

// `file_avail()` as REAPER has it: while @serialize reads a saved state, the number of values
// left in it (ysfx says only 1 or 0). Plugins that check for their whole state before reading
// it – `file_avail(0) >= 11 ? (…)`, e.g. "Classic Stereo Loudness Meter" – never read it
// otherwise, so their settings came back as defaults. Other files as ysfx has them.
static EEL_F NSEEL_CGEN_CALL mc_file_avail(void *opaque, EEL_F *handle_)
{
    int32_t handle = (int32_t)std::floor(*handle_ + 0.5);
    if (handle < 0)
        return 0;
    ysfx_t *fx = (ysfx_t *)opaque;
    std::unique_lock<ysfx::mutex> lock;
    ysfx_file_t *file = ysfx_get_file(fx, (uint32_t)handle, lock);
    if (!file)
        return 0;
    if (auto *serializer = dynamic_cast<ysfx_serializer_t *>(file)) {
        if (serializer->m_write == 0 && serializer->m_buffer) {
            size_t size = serializer->m_buffer->size();
            return (EEL_F)(size > serializer->m_pos ? (size - serializer->m_pos) / 4 : 0);
        }
    }
    return file->avail();
}

// Registers MasterChain's functions in place of ysfx's of the same name (looked up first, as
// they are added after). Call once ysfx has set up its own (after the first `ysfx_new`).
void mc_ysfx_install_functions()
{
    static std::once_flag once;
    std::call_once(once, [] {
        NSEEL_addfunc_retval("file_avail", 1, NSEEL_PProc_THIS, &mc_file_avail);
    });
}

}
