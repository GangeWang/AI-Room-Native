"""Validate local Windows build inputs before following paths or passing them to MSBuild."""
import ctypes
from pathlib import Path, PureWindowsPath
import re
import stat

from check_windows_tests import require


def local_spelling(value, label):
    # UNC, device paths, URI sources and MSBuild property/list expansion are not directories.
    # Do not include a rejected source in CI logs: it might be a URL with credentials.
    raw = str(value)
    error = f"{label} must be one absolute local drive path"
    require(re.match(r"^[a-zA-Z]:[\\/]", raw), error)
    require(not re.search(r'[;,%$:*?"<>|\x00-\x1f]|@\(', raw[2:]), error)
    path = PureWindowsPath(raw)
    require(all(not part.endswith((" ", ".")) for part in path.parts[1:]), error)
    return path


def drive_type(root):
    # GetDriveTypeW works on the drive root, without opening anything beneath it.
    return ctypes.windll.kernel32.GetDriveTypeW(ctypes.c_wchar_p(root))


def directory(value, label, *, create=False):
    path = local_spelling(value, label)
    require(drive_type(path.anchor) in (2, 3, 6), f"{label} cannot be a network or unknown drive")
    # Walk from the top. Calling resolve(), exists() or is_dir() on a path with
    # an intermediate junction could already contact a remote server.
    current = Path(path.anchor)
    for part in path.parts[1:]:
        current /= part
        try:
            info = current.lstat()
        except FileNotFoundError:
            require(create, f"Missing local directory for {label}")
            current.mkdir()
            info = current.lstat()
        require(stat.S_ISDIR(info.st_mode) and not info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT,
                f"{label} must contain only ordinary directories")
    return current
