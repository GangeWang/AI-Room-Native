#pragma once

#ifdef _WIN32
#include <stddef.h>
#include <stdint.h>
#include <wchar.h>

/// Moves one file or folder to the Recycle Bin of its drive and writes where it
/// went. Returns an HRESULT. E_ABORT means that this drive has no bin to use,
/// or that the item does not fit in it; the item is then still in its place.
/// `recycle` is 0 only in a test: Windows would then delete the item for good.
int32_t airoom_move_to_recycle_bin(const wchar_t *path, int recycle, wchar_t *destination, size_t capacity);
#endif
