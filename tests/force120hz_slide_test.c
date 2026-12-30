// SPDX-License-Identifier: GPL-3.0-only
#include "../Cyanide/tweaks/force120hz_slide.h"
#include <stdio.h>

int main(void)
{
    const uint64_t localGet = UINT64_C(0x180110000);
    const uint64_t localSet = UINT64_C(0x180120000);
    const uint64_t stock = UINT64_C(0x1c5917a1c);
    unsigned passed = 0;
#define CHECK(condition) do { if (!(condition)) return 1; ++passed; } while (0)
    CHECK(force120hz_match_remote_stock(localGet, localGet,
          localSet, localSet, stock, stock));
    CHECK(force120hz_match_remote_stock(localGet, localGet + 0x80000,
          localSet, localSet + 0x80000, stock, stock + 0x80000));
    CHECK(force120hz_match_remote_stock(localGet, localGet - 0x4000,
          localSet, localSet - 0x4000, stock, stock - 0x4000));
    CHECK(!force120hz_match_remote_stock(localGet, localGet + 0x80000,
           localSet, localSet + 0x40000, stock, stock + 0x80000));
    CHECK(!force120hz_match_remote_stock(localGet, localGet + 0x1000,
           localSet, localSet + 0x1000, stock, stock + 0x1000));
    CHECK(!force120hz_match_remote_stock(localGet, localGet + 0x80000,
           localSet, localSet + 0x80000, stock, stock + 0x40000));
    CHECK(!force120hz_match_remote_stock(localGet, localGet + 0x40000000,
           localSet, localSet + 0x40000000, stock, stock + 0x40000000));
    CHECK(!force120hz_match_remote_stock(0, localGet,
           localSet, localSet, stock, stock));
    CHECK(force120hz_selector_available(true, 0, 0));
    CHECK(!force120hz_selector_available(true, UINT64_C(0x1000), 0));
    CHECK(!force120hz_selector_available(true, 0, UINT64_C(0x1000)));
    CHECK(!force120hz_selector_available(false, 0, 0));
    CHECK(force120hz_owned_environment(true, UINT64_C(0x1000), UINT64_C(0x1000)));
    CHECK(!force120hz_owned_environment(true, UINT64_C(0x2000), UINT64_C(0x1000)));
    CHECK(!force120hz_owned_environment(true, UINT64_C(0x1000), 0));
    CHECK(!force120hz_owned_environment(false, UINT64_C(0x1000), UINT64_C(0x1000)));
    CHECK(force120hz_can_resume_cleanup(true, 0, UINT64_C(0x1000)));
    CHECK(force120hz_can_resume_cleanup(true, 0, 0));
    CHECK(force120hz_can_resume_cleanup(true, UINT64_C(0x1000), UINT64_C(0x1000)));
    CHECK(!force120hz_can_resume_cleanup(true, UINT64_C(0x2000), UINT64_C(0x1000)));
    CHECK(!force120hz_can_resume_cleanup(true, UINT64_C(0x1000), 0));
    CHECK(!force120hz_can_resume_cleanup(false, 0, UINT64_C(0x1000)));
#undef CHECK
    printf("FORCE120_POLICY PASS %u/22\n", passed);
    return 0;
}
