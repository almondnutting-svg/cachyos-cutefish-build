#!/usr/bin/env bash

cf_check_tar_paths() {
    local archive="$1"
    # Validate member names AND symlink/hardlink targets. Minisign authenticates
    # the publisher, while this rejects path traversal before extraction.
    if ! python3 - "$archive" <<'TARVALIDATE'
import posixpath
import sys
import tarfile

archive = sys.argv[1]

def unsafe(path):
    if not path or path.startswith("/") or "\x00" in path:
        return True
    normalized = posixpath.normpath(path)
    return (normalized in ("..", ".") and path not in (".", "./")) or normalized.startswith("../")

try:
    with tarfile.open(archive, "r:*") as tf:
        for member in tf.getmembers():
            name = member.name
            if unsafe(name):
                raise ValueError(f"unsafe archive member path: {name!r}")
            if member.issym():
                link = member.linkname
                resolved_link = posixpath.normpath(posixpath.join(posixpath.dirname(name), link))
                if link.startswith("/") or unsafe(resolved_link):
                    raise ValueError(f"unsafe symbolic-link target: {name!r} -> {link!r}")
            elif member.islnk():
                link = member.linkname
                if unsafe(link):
                    raise ValueError(f"unsafe hard-link target: {name!r} -> {link!r}")
            elif not (member.isfile() or member.isdir()):
                raise ValueError(f"unsupported special file in archive: {name!r}")
except Exception as exc:
    print(f"[ERROR] Unsafe or invalid archive {archive}: {exc}", file=sys.stderr)
    raise SystemExit(1)
TARVALIDATE
    then
        cf_die "Archive path/link validation failed: $archive"
    fi
}
