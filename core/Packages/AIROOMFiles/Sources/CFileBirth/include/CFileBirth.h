#pragma once
#include <stdint.h>

typedef struct {
    uint64_t device;
    uint64_t inode;
    int64_t seconds;
    uint32_t nanoseconds;
} AIROOMDirectoryInfo;

// Returns errno, including ENOTSUP when creation time is unavailable.
int airoom_directory_info(const char *path, AIROOMDirectoryInfo *result);

// Read a pinned descriptor rather than resolving the temporary name again.
int airoom_open_birth(int descriptor, AIROOMDirectoryInfo *result);
