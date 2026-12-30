"""Remove only DerivedData owned by a deleted Worktrunk checkout."""

import plistlib
import shutil
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError


def gone(worktree):
    try:
        worktree.lstat()
    except FileNotFoundError:
        return True
    return False


def clean(worktree):
    home = Path.home().resolve()
    # Match the configured ~/.worktrees/<repo>/<sanitized-branch> layout.
    if (
        worktree.parent.parent != home / ".worktrees"
        or worktree.resolve() != worktree
        or not gone(worktree)
    ):
        return

    developer = home / "Library/Developer"
    for pattern in (
        "Xcode/DerivedData/*/info.plist",
        "MobileBuildMCP/workspaces/*/DerivedData/*/info.plist",
    ):
        for info in developer.glob(pattern):
            try:
                if info.resolve() != info or not info.is_file():
                    continue
                metadata = plistlib.loads(info.read_bytes())
                workspace = metadata.get("WorkspacePath") if isinstance(metadata, dict) else None
                if not isinstance(workspace, str) or worktree not in Path(workspace).parents:
                    continue
                if worktree not in Path(workspace).resolve().parents:
                    continue
                if not gone(worktree):
                    return
                shutil.rmtree(info.parent)
            except (FileNotFoundError, plistlib.InvalidFileException, ExpatError, ValueError):
                continue
            except (OSError, RuntimeError) as error:
                print(f"Could not clean {info.parent}: {error}", file=sys.stderr)


if __name__ == "__main__":
    clean(Path(sys.argv[1]))
