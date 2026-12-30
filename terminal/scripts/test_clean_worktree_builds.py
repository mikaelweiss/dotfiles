import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path


class WorktreeCleanupTest(unittest.TestCase):
    def test_only_remove_builds_owned_by_the_deleted_checkout(self):
        hook = Path(__file__).resolve().parents[1] / "bin/worktree-cleanup"
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp).resolve()
            worktree = home / ".worktrees/repo/feature"
            worktree.mkdir(parents=True)
            developer = home / "Library/Developer"
            xcode = developer / "Xcode/DerivedData"
            mobile = developer / "MobileBuildMCP/workspaces/app/DerivedData"

            def build(path, owner, fmt=plistlib.FMT_XML):
                path.mkdir(parents=True)
                metadata = {"WorkspacePath": str(owner / "App.xcodeproj")}
                (path / "info.plist").write_bytes(plistlib.dumps(metadata, fmt=fmt))
                return path

            owned = [build(xcode / "App", worktree),
                     build(mobile / "App", worktree / "ios", plistlib.FMT_BINARY)]
            sibling = build(mobile / "Other", worktree.with_name("feature-2"))
            escaped = build(xcode / "Other", worktree / "../other")
            external = build(home / "external", worktree)
            (xcode / "Link").symlink_to(external)
            malformed = xcode / "Broken"
            malformed.mkdir()
            (malformed / "info.plist").write_bytes(b"invalid")

            def cleanup():
                subprocess.run(
                    [hook, "feature", worktree], check=True,
                    env=dict(os.environ, HOME=str(home), HERDR_ENV="", HC_TERMINAL_ID=""),
                )

            # Invoke the helper directly while the checkout still exists.
            subprocess.run(
                ["python3", "-I", Path(__file__).with_name("clean-worktree-builds.py"), worktree],
                check=True, env=dict(os.environ, HOME=str(home)),
            )
            self.assertTrue(all(path.exists() for path in owned))
            worktree.rmdir()
            cleanup()
            cleanup()
            for path in owned:
                self.assertFalse(path.exists())
            for path in (sibling, escaped, external, malformed, xcode / "Link"):
                self.assertTrue(path.exists())


if __name__ == "__main__":
    unittest.main()
