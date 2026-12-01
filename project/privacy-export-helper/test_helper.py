"""Exercise helper rejection paths without requesting administrator privileges."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class MetadataHelperTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="ShichiZip-helper-tests-")
        cls.root = Path(cls.temporary.name)
        source = Path(__file__).with_name("main.c").resolve()
        cls.helper = cls.root / "helper"
        subprocess.run(["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", str(source), "-o", str(cls.helper)], check=True)
        # Spoof only the euid check for validation-path tests. Invalid inputs
        # must be rejected before the code can fork/execute xattr. This process
        # retains the real unprivileged identity throughout.
        wrapper = cls.root / "validation.c"
        wrapper.write_text(
            '#include <unistd.h>\n'
            'static uid_t validation_euid(void) { return 0; }\n'
            '#define geteuid validation_euid\n'
            '#include "' + str(source) + '"\n'
        )
        cls.validation = cls.root / "validation"
        subprocess.run(["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", str(wrapper), "-o", str(cls.validation)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    def fixture(self, label):
        directory = self.root / (".ShichiZip-privacy-" + label)
        directory.mkdir(mode=0o700)
        file = directory / "report.txt"
        file.write_text("private report")
        info = file.stat()
        args = ["--clear", str(info.st_uid or 501), str(info.st_dev), str(info.st_ino), str(info.st_size), str(file)]
        return directory, file, args

    def invoke(self, executable, args):
        return subprocess.run([str(executable)] + args, capture_output=True, timeout=10).returncode

    def test_requires_explicit_operation_and_arguments(self):
        self.assertEqual(self.invoke(self.helper, []), 64)

    @unittest.skipIf(os.geteuid() == 0, "Requires a non-root test runner")
    def test_unprivileged_process_cannot_clear_any_file(self):
        _, file, args = self.fixture("unprivileged")
        self.assertEqual(self.invoke(self.helper, args), 77)
        self.assertEqual(file.read_text(), "private report")

    def test_changed_inode_is_rejected_before_any_cleanup(self):
        _, file, args = self.fixture("inode")
        args[3] = str(int(args[3]) + 1)
        self.assertEqual(self.invoke(self.validation, args), 65)
        self.assertEqual(file.read_text(), "private report")

    def test_symbolic_link_is_not_followed(self):
        directory, file, args = self.fixture("symlink")
        target = directory / "target"
        file.rename(target)
        file.symlink_to(target)
        self.assertEqual(self.invoke(self.validation, args), 65)
        self.assertEqual(target.read_text(), "private report")

    def test_hardlinked_file_is_rejected(self):
        directory, file, args = self.fixture("hardlink")
        os.link(file, directory / "another-name")
        self.assertEqual(self.invoke(self.validation, args), 65)

    def test_nonprivate_directory_is_rejected(self):
        directory, _, args = self.fixture("permissions")
        directory.chmod(0o755)
        self.assertEqual(self.invoke(self.validation, args), 65)

    def test_non_job_directory_is_rejected(self):
        directory, _, args = self.fixture("name")
        renamed = directory.with_name("unrelated")
        directory.rename(renamed)
        args[-1] = str(renamed / "report.txt")
        self.assertEqual(self.invoke(self.validation, args), 64)

    def test_published_file_still_requires_exact_inode(self):
        directory, file, args = self.fixture("published-inode")
        published = self.root / "published-archive.zip"
        file.rename(published)
        args[0] = "--clear-published"
        args[3] = str(int(args[3]) + 1)
        args[-1] = str(published)
        self.assertEqual(self.invoke(self.validation, args), 65)
        self.assertEqual(published.read_text(), "private report")

    def test_published_file_does_not_follow_replacement_symlink(self):
        _, file, args = self.fixture("published-symlink")
        published = self.root / "published-report.txt"
        published.symlink_to(file)
        args[0] = "--clear-published"
        args[-1] = str(published)
        self.assertEqual(self.invoke(self.validation, args), 65)
        self.assertEqual(file.read_text(), "private report")


if __name__ == "__main__":
    unittest.main()
