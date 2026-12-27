"""launchd_settings.py 的单元测试：在临时目录里读写设置文件，不碰真实模拟器。"""

import json
import plistlib
import tempfile
import unittest
from pathlib import Path

import launchd_settings
from launchd_settings import disable_services, restore_services

# 别的来源写进文件的条目：系统自己写的 false，以及别人关掉的服务。
OTHER_SETTINGS = {"com.apple.pairedsyncd": False, "com.example.turned-off": True}


class LaunchdSettingsTestCase(unittest.TestCase):
  def setUp(self):
    temporary_directory = tempfile.TemporaryDirectory()
    self.addCleanup(temporary_directory.cleanup)
    # 从没开过机的设备还没有这个目录
    self.directory = Path(temporary_directory.name) / "device"
    self.settings_path = self.directory / launchd_settings.SETTINGS_FILE_NAME
    self.record_path = self.directory / launchd_settings.RECORD_FILE_NAME

  def write_settings(self, settings):
    self.directory.mkdir(exist_ok=True)
    self.settings_path.write_bytes(plistlib.dumps(settings))

  def read_settings(self):
    return plistlib.loads(self.settings_path.read_bytes())


class DisableServicesTests(LaunchdSettingsTestCase):
  def test_creates_private_directory_for_device_that_never_booted(self):
    self.assertFalse(self.directory.exists(), "baseline: a new device has no settings directory")

    disabled = disable_services(self.directory, ["a", "b"])

    self.assertEqual(disabled, ["a", "b"], "should report both services as newly disabled")
    self.assertEqual(self.read_settings(), {"a": True, "b": True}, "should disable both services")
    self.assertEqual(
      self.directory.stat().st_mode & 0o777, 0o700, "directory should be private to the user",
    )

  def test_keeps_entries_written_by_others(self):
    self.write_settings(OTHER_SETTINGS)

    disable_services(self.directory, ["a"])

    self.assertEqual(
      self.read_settings(), {**OTHER_SETTINGS, "a": True}, "should only add its own entry",
    )

  def test_second_run_changes_nothing(self):
    disable_services(self.directory, ["a"])
    record = self.record_path.read_text()

    self.assertEqual(disable_services(self.directory, ["a"]), [], "nothing is newly disabled")
    self.assertEqual(self.read_settings(), {"a": True}, "service should stay disabled")
    self.assertEqual(self.record_path.read_text(), record, "record should stay the same")

  def test_unreadable_settings_are_not_overwritten(self):
    self.directory.mkdir()
    for content in [b"garbage", b"<?xml version='1.0'?><plist><dict>", plistlib.dumps(["a"])]:
      with self.subTest(content=content):
        self.settings_path.write_bytes(content)

        with self.assertRaises(ValueError, msg="should refuse a file it does not understand"):
          disable_services(self.directory, ["a"])

        self.assertEqual(self.settings_path.read_bytes(), content, "file should be untouched")
        self.assertFalse(self.record_path.exists(), "nothing was changed, so nothing to record")


class RestoreServicesTests(LaunchdSettingsTestCase):
  def test_returns_settings_to_what_they_were(self):
    # b 原来有一条明确的 false，恢复后应该还是 false，而不是被删掉
    original = {**OTHER_SETTINGS, "b": False}
    self.write_settings(original)
    disable_services(self.directory, ["a", "b"])
    self.assertEqual(
      self.read_settings(), {**OTHER_SETTINGS, "a": True, "b": True},
      "baseline: both services are disabled",
    )

    restored = restore_services(self.directory)

    self.assertEqual(sorted(restored), ["a", "b"], "should report both services as restored")
    self.assertEqual(self.read_settings(), original, "settings should be back to the original")
    self.assertFalse(self.record_path.exists(), "record should be gone once all is restored")

  def test_restores_only_services_dropped_from_the_list(self):
    disable_services(self.directory, ["kept", "dropped"])

    self.assertEqual(
      restore_services(self.directory, keep=["kept"]), ["dropped"],
      "should restore only the service no longer on the list",
    )
    self.assertEqual(self.read_settings(), {"kept": True}, "the other one should stay disabled")
    self.assertEqual(
      restore_services(self.directory), ["kept"], "the kept service can still be restored later",
    )

  def test_leaves_services_disabled_by_others(self):
    self.write_settings({"a": True})
    self.assertEqual(
      disable_services(self.directory, ["a"]), [], "baseline: someone else already disabled it",
    )

    self.assertEqual(restore_services(self.directory), [], "should not restore others' choice")
    self.assertEqual(self.read_settings(), {"a": True}, "service should stay disabled")

  def test_leaves_services_reenabled_by_others(self):
    disable_services(self.directory, ["a"])
    self.write_settings({"a": False})  # 相当于有人执行了 launchctl enable

    self.assertEqual(restore_services(self.directory), [], "there is nothing left to restore")
    self.assertEqual(self.read_settings(), {"a": False}, "should keep the newer value")
    self.assertFalse(self.record_path.exists(), "the outdated record should be gone")

  def test_untouched_device_stays_untouched(self):
    self.assertEqual(restore_services(self.directory), [], "nothing was ever disabled")
    self.assertFalse(self.directory.exists(), "should not create a directory just to restore")

    self.write_settings(OTHER_SETTINGS)
    content = self.settings_path.read_bytes()
    self.assertEqual(restore_services(self.directory), [], "others' entries are not ours to restore")
    self.assertEqual(self.settings_path.read_bytes(), content, "file should not be rewritten")

  def test_record_without_settings_is_dropped(self):
    disable_services(self.directory, ["a"])
    self.settings_path.unlink()
    self.assertEqual(
      json.loads(self.record_path.read_text()), {"a": None}, "baseline: the record is still there",
    )

    self.assertEqual(restore_services(self.directory), [], "there is nothing left to restore")
    self.assertFalse(self.settings_path.exists(), "should not recreate the settings file")
    self.assertFalse(self.record_path.exists(), "the outdated record should be gone")


if __name__ == "__main__":
  unittest.main()
