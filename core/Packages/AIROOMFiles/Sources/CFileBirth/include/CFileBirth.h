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
