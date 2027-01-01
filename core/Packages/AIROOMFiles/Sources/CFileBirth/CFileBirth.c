// AIROOMFiles links this shim only on Linux. Other hosts compile it empty.
#ifdef __linux__
#define _GNU_SOURCE
#include "CFileBirth.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

int airoom_directory_info(const char *path, AIROOMDirectoryInfo *result) {
    struct statx entry;
    const unsigned int required = STATX_TYPE | STATX_INO | STATX_BTIME;
    if (statx(AT_FDCWD, path, AT_SYMLINK_NOFOLLOW, required, &entry) != 0)
        return errno;
    if ((entry.stx_mask & required) != required)
        return ENOTSUP;
    if (!S_ISDIR(entry.stx_mode))
        return ENOTDIR;
    result->device = makedev(entry.stx_dev_major, entry.stx_dev_minor);
    result->inode = entry.stx_ino;
    result->seconds = entry.stx_btime.tv_sec;
    result->nanoseconds = entry.stx_btime.tv_nsec;
    return 0;
}

int airoom_open_birth(int descriptor, AIROOMDirectoryInfo *result) {
    struct statx entry;
    if (statx(descriptor, "", AT_EMPTY_PATH, STATX_BTIME, &entry) != 0)
        return errno;
    if (!(entry.stx_mask & STATX_BTIME))
        return ENOTSUP;
    result->seconds = entry.stx_btime.tv_sec;
    result->nanoseconds = entry.stx_btime.tv_nsec;
    return 0;
}

#endif
