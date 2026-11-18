"""Exercise installation in temporary directories without loading Hammerspoon."""

from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
LOADER = 'require("omniwm-quake-focus-config")'


class QuakeInstallTests(unittest.TestCase):
    def install(self, directory, *args):
        return subprocess.run(
            ["bash", str(ROOT / "setup.sh"), "--config-dir", str(directory), *args],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )

    def test_default_install_copies_module_without_activation(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory)
            self.install(config)
            self.assertTrue((config / "omniwm-workspace-chooser/quake_focus.lua").is_file())
            self.assertFalse((config / "omniwm-quake-focus-config.lua").exists())
            self.assertNotIn(LOADER, (config / "init.lua").read_text())

    def test_opt_in_preserves_existing_configuration_and_has_one_loader(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory)
            existing_init = '-- Existing personal configuration\nrequire("omniwm-workspace-chooser-config")\n'
            (config / "init.lua").write_text(existing_init)
            chooser = config / "omniwm-workspace-chooser-config.lua"
            chooser.write_text("-- Existing chooser preferences\n")
            self.install(config, "--with-quake-focus")
            quake = config / "omniwm-quake-focus-config.lua"
            self.assertTrue(quake.is_file())
            quake.write_text("-- Existing Quake preferences\n")
            self.install(config, "--with-quake-focus")
            content = (config / "init.lua").read_text()
            self.assertTrue(content.startswith(existing_init))
            self.assertEqual(content.count(LOADER), 1)
            self.assertEqual(chooser.read_text(), "-- Existing chooser preferences\n")
            self.assertEqual(quake.read_text(), "-- Existing Quake preferences\n")
            backups = list(config.glob("omniwm-workspace-chooser-backup.*/init.lua"))
            self.assertTrue(any(path.read_text() == existing_init for path in backups))

    def test_single_quoted_loader_is_not_duplicated(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory)
            existing = "require 'omniwm-quake-focus-config'\n"
            (config / "init.lua").write_text(existing)
            self.install(config, "--with-quake-focus")
            self.assertEqual((config / "init.lua").read_text().count("omniwm-quake-focus-config"), 1)


if __name__ == "__main__":
    unittest.main()
