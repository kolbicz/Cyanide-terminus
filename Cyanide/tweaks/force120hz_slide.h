// SPDX-License-Identifier: GPL-3.0-only
#ifndef CYANIDE_FORCE120HZ_SLIDE_H
#define CYANIDE_FORCE120HZ_SLIDE_H

#include <stdbool.h>
#include <stdint.h>

// Inputs are PAC-stripped code pointers. Two independent libobjc symbols
// must have the same 16 KiB shared-cache slide difference between processes.
// The caller also pins the exact local cache UUID and stock method address.
static inline bool force120hz_match_remote_stock(
    uint64_t localA, uint64_t remoteA,
    uint64_t localB, uint64_t remoteB,
    uint64_t localStock, uint64_t remoteCurrent)
{
    if (!localA || !remoteA || !localB || !remoteB ||
        !localStock || !remoteCurrent) return false;
    int64_t firstDelta = (int64_t)remoteA - (int64_t)localA;
    int64_t secondDelta = (int64_t)remoteB - (int64_t)localB;
    if (firstDelta != secondDelta ||
        (firstDelta & INT64_C(0x3fff)) != 0 ||
        firstDelta < -INT64_C(0x20000000) ||
        firstDelta > INT64_C(0x20000000)) return false;
    int64_t expected = (int64_t)localStock + firstDelta;
    return expected > 0 && (uint64_t)expected == remoteCurrent;
}

// Associated values are owned only when the private Cyanide marker and the
// selector observed by objc_getAssociatedObject are the same object. A stock
// method with somebody else's association must never be overwritten/cleared.
static inline bool force120hz_selector_available(bool readOK,
                                                  uint64_t selectorValue,
                                                  uint64_t privateValue)
{
    return readOK && selectorValue == 0 && privateValue == 0;
}

static inline bool force120hz_owned_environment(bool readOK,
                                                 uint64_t selectorValue,
                                                 uint64_t privateValue)
{
    return readOK && privateValue != 0 && selectorValue == privateValue;
}

// After the method is stock again, a previous cleanup may already have
// cleared the public association or the private one. A remaining nonzero
// public value must still be the Cyanide-owned dictionary.
static inline bool force120hz_can_resume_cleanup(bool readOK,
                                                  uint64_t selectorValue,
                                                  uint64_t privateValue)
{
    return readOK && (selectorValue == 0 ||
        (privateValue != 0 && selectorValue == privateValue));
}

#endif
