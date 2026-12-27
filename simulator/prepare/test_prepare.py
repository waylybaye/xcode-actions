"""prepare.py 的单元测试：纯函数直接测，main() 的编排用假的 simctl 测（不碰真实模拟器）。

运行：python3 -m unittest discover -s simulator/prepare
"""

import contextlib
import io
import json
import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import launchd_settings
import prepare
from prepare import find_device, select_runtime, version_key
from unneeded_services import UNNEEDED_SERVICE_LABELS


def make_runtime(version, device_types, platform="iOS", is_available=True):
  """按 `simctl list runtimes --json` 的形状造一条 runtime。"""
  return {
    "platform": platform,
    "version": version,
    "isAvailable": is_available,
    "identifier": f"com.apple.CoreSimulator.SimRuntime.{platform}-{version.replace('.', '-')}",
    "supportedDeviceTypes": [{"name": name} for name in device_types],
  }


# 模拟一台同时装着多代 runtime 的机器：
# - iOS 27.1 是只含新机型的专用 runtime，不支持 iPhone 16
# - iOS 27.9 版本最高但不可用（isAvailable = false）
RUNTIMES = [
  make_runtime("18.9", ["iPhone 16"]),
  make_runtime("18.10", ["iPhone 16"]),
  make_runtime("27.0", ["iPhone 16", "iPhone 18"]),
  make_runtime("27.1", ["iPhone 18"]),
  make_runtime("27.9", ["iPhone 16", "iPhone 18"], is_available=False),
  make_runtime("27.2", ["iPhone 16", "iPhone 18"], platform="tvOS"),
]

IOS_18_10 = "com.apple.CoreSimulator.SimRuntime.iOS-18-10"
IOS_27_0 = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
IOS_27_1 = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"


class SelectRuntimeTests(unittest.TestCase):
  def test_picks_highest_runtime_within_major_version(self):
    self.assertLess(
      version_key("18.9"), version_key("18.10"),
      "baseline: 18.10 must sort after 18.9 numerically",
    )
    self.assertEqual(
      select_runtime(RUNTIMES, "iPhone 16", "18"), IOS_18_10,
      "should pick 18.10 over 18.9 for major version 18",
    )

  def test_skips_newer_runtime_that_does_not_support_device_type(self):
    self.assertEqual(
      select_runtime(RUNTIMES, "iPhone 18", "27"), IOS_27_1,
      "baseline: 27.1 is the highest available iOS 27 runtime",
    )
    self.assertEqual(
      select_runtime(RUNTIMES, "iPhone 16", "27"), IOS_27_0,
      "should fall back to 27.0 because 27.1 does not support iPhone 16",
    )

  def test_empty_major_version_searches_all_ios_runtimes(self):
    self.assertEqual(
      select_runtime(RUNTIMES, "iPhone 16", ""), IOS_27_0,
      "should pick the highest runtime supporting iPhone 16 across majors",
    )

  def test_ignores_unavailable_and_non_ios_runtimes(self):
    self.assertEqual(
      select_runtime(RUNTIMES, "iPhone 18", ""), IOS_27_1,
      "should ignore unavailable iOS 27.9 and tvOS 27.2",
    )

  def test_returns_none_when_no_runtime_supports_device_type(self):
    self.assertIsNone(
      select_runtime(RUNTIMES, "iPhone 99", ""),
      "unknown device type should yield no runtime",
    )
    self.assertIsNone(
      select_runtime(RUNTIMES, "iPhone 18", "18"),
      "iOS 18 runtimes do not support iPhone 18",
    )


class FindDeviceTests(unittest.TestCase):
  DEVICES = {
    IOS_18_10: [
      {"name": "CI Phone", "udid": "UDID-18", "isAvailable": True},
    ],
    IOS_27_0: [
      {"name": "Other Phone", "udid": "UDID-OTHER", "isAvailable": True},
      {"name": "CI Phone", "udid": "UDID-BROKEN", "isAvailable": False},
      {"name": "CI Phone", "udid": "UDID-27", "isAvailable": True},
    ],
  }

  def test_matches_name_within_requested_runtime_only(self):
    self.assertEqual(
      find_device(self.DEVICES, IOS_18_10, "CI Phone"), "UDID-18",
      "should find the iOS 18.10 device, not the same-named iOS 27.0 one",
    )

  def test_skips_unavailable_device_with_same_name(self):
    self.assertEqual(
      find_device(self.DEVICES, IOS_27_0, "CI Phone"), "UDID-27",
      "should skip the unavailable device and differently named devices",
    )

  def test_returns_none_when_device_is_missing(self):
    self.assertIsNone(
      find_device(self.DEVICES, IOS_27_0, "Missing Phone"),
      "no device has this name",
    )
    self.assertIsNone(
      find_device(self.DEVICES, IOS_27_1, "CI Phone"),
      "runtime without any device should yield nothing",
    )


class MainTests(unittest.TestCase):
  """main() 的编排：simctl 全部替换成假实现，不创建真实设备。"""

  EXISTING_UDID = "UDID-EXISTING"
  CREATED_UDID = "UDID-CREATED"

  def setUp(self):
    # 代替 /private/var/tmp：同一个用例里连跑几次 main()，设备的 launchd 设置会留着
    temporary_directory = tempfile.TemporaryDirectory()
    self.addCleanup(temporary_directory.cleanup)
    self.settings_root = Path(temporary_directory.name)

  def disabled_services(self, udid):
    """设备的 launchd 设置里关掉了哪些服务；还没有设置文件时返回 None。"""
    path = self.settings_root / udid / launchd_settings.SETTINGS_FILE_NAME
    if not path.exists():
      return None
    return {label for label, is_disabled in plistlib.loads(path.read_bytes()).items() if is_disabled}

  def run_main(self, environment, existing_devices, create_error=None, uninstall_error=None):
    """跑一次 main()，返回 (退出码, step output 内容, stdout, 被 shutdown 的 UDID 列表)。

    对设备的操作（shutdown / boot / uninstall）另按发生顺序记在 self.device_events 里，
    启动那一刻关着哪些服务记在 self.disabled_at_boot 里。
    """
    self.disabled_at_boot = None
    simctl_calls = []
    shutdown_udids = []
    device_events = []

    def fake_shutdown(udid):
      shutdown_udids.append(udid)
      device_events.append(("shutdown", udid))

    def fake_boot(udid):
      self.disabled_at_boot = self.disabled_services(udid)
      device_events.append(("boot", udid))

    def fake_run_simctl(*arguments):
      simctl_calls.append(arguments)
      if arguments == ("list", "runtimes", "--json"):
        return json.dumps({"runtimes": RUNTIMES})
      if arguments == ("list", "devices", "--json"):
        return json.dumps({"devices": existing_devices})
      if arguments[0] == "create":
        if create_error is not None:
          raise create_error
        return self.CREATED_UDID + "\n"
      if arguments[0] == "uninstall":
        device_events.append(arguments)
        if uninstall_error is not None:
          raise uninstall_error
        return ""
      raise AssertionError(f"unexpected simctl call: {arguments}")

    with tempfile.TemporaryDirectory() as directory:
      output_path = os.path.join(directory, "github-output")
      full_environment = {"GITHUB_OUTPUT": output_path, **environment}
      stdout = io.StringIO()
      with mock.patch.dict(os.environ, full_environment, clear=True), \
          mock.patch.object(prepare, "run_simctl", fake_run_simctl), \
          mock.patch.object(prepare, "shutdown_quietly", fake_shutdown), \
          mock.patch.object(prepare, "boot_and_wait", fake_boot), \
          mock.patch.object(
            launchd_settings, "settings_directory", lambda udid: self.settings_root / udid,
          ), \
          contextlib.redirect_stdout(stdout):
        exit_code = prepare.main()
      step_output = ""
      if os.path.exists(output_path):
        with open(output_path, encoding="utf-8") as output_file:
          step_output = output_file.read()

    self.simctl_calls = simctl_calls
    self.device_events = device_events
    return exit_code, step_output, stdout.getvalue(), shutdown_udids

  def test_creates_device_when_none_exists(self):
    exit_code, step_output, _, shutdown_udids = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "18"},
      existing_devices={},
    )

    self.assertEqual(exit_code, 0, "creating a device should succeed")
    self.assertIn(
      ("create", "CI Phone", "iPhone 16", IOS_18_10), self.simctl_calls,
      "should create the device with the given name on the selected runtime",
    )
    self.assertEqual(step_output, f"udid={self.CREATED_UDID}\n", "should output the created UDID")
    self.assertEqual(shutdown_udids, [], "a freshly created device needs no shutdown")

  def test_reuses_and_shuts_down_existing_device(self):
    existing_devices = {
      IOS_18_10: [{"name": "CI Phone", "udid": self.EXISTING_UDID, "isAvailable": True}],
    }

    exit_code, step_output, _, shutdown_udids = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "18"},
      existing_devices,
    )

    self.assertEqual(exit_code, 0, "reusing a device should succeed")
    self.assertFalse(
      any(call[0] == "create" for call in self.simctl_calls),
      "should not create a device when one already exists",
    )
    self.assertEqual(step_output, f"udid={self.EXISTING_UDID}\n", "should output the existing UDID")
    self.assertEqual(
      shutdown_udids, [self.EXISTING_UDID],
      "should shut the reused device down exactly once",
    )

  def test_uninstall_reboots_reused_device_then_removes_each_app(self):
    exit_code, step_output, _, _ = self.run_main(
      {
        "DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "18",
        "UNINSTALL": "com.example.first  com.example.second\ncom.example.third\n",
      },
      existing_devices={
        IOS_18_10: [{"name": "CI Phone", "udid": self.EXISTING_UDID, "isAvailable": True}],
      },
    )

    self.assertEqual(exit_code, 0, "uninstalling apps should succeed")
    self.assertEqual(
      self.device_events,
      [
        ("shutdown", self.EXISTING_UDID),
        ("boot", self.EXISTING_UDID),
        ("uninstall", self.EXISTING_UDID, "com.example.first"),
        ("uninstall", self.EXISTING_UDID, "com.example.second"),
        ("uninstall", self.EXISTING_UDID, "com.example.third"),
      ],
      "should shut down, boot, then uninstall every listed app",
    )
    self.assertEqual(step_output, f"udid={self.EXISTING_UDID}\n", "should output the UDID once")

  def test_uninstall_boots_newly_created_device(self):
    exit_code, step_output, _, _ = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "UNINSTALL": "com.example.app"},
      existing_devices={},
    )

    self.assertEqual(exit_code, 0, "uninstalling on a new device should succeed")
    self.assertEqual(
      self.device_events,
      [("boot", self.CREATED_UDID), ("uninstall", self.CREATED_UDID, "com.example.app")],
      "a new device should end up booted just like a reused one",
    )
    self.assertEqual(step_output, f"udid={self.CREATED_UDID}\n", "should output the created UDID")

  def test_blank_uninstall_leaves_device_shut_down(self):
    existing_devices = {
      IOS_18_10: [{"name": "CI Phone", "udid": self.EXISTING_UDID, "isAvailable": True}],
    }
    for uninstall in [None, "", " \n "]:
      with self.subTest(uninstall=uninstall):
        environment = {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "18"}
        if uninstall is not None:
          environment["UNINSTALL"] = uninstall
        exit_code, _, _, _ = self.run_main(environment, existing_devices)

        self.assertEqual(exit_code, 0, "a blank uninstall list should succeed")
        self.assertEqual(
          self.device_events, [("shutdown", self.EXISTING_UDID)],
          "should neither boot nor uninstall without a bundle identifier",
        )

  def test_uninstall_failure_fails_but_still_outputs_udid(self):
    uninstall_error = subprocess.CalledProcessError(
      returncode=1, cmd=["xcrun", "simctl", "uninstall"], stderr="Uninstall failed\n",
    )

    exit_code, step_output, stdout, _ = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "UNINSTALL": "com.example.app"},
      existing_devices={}, uninstall_error=uninstall_error,
    )

    self.assertEqual(exit_code, 1, "a failing uninstall should fail the step")
    self.assertIn(
      "::error::xcrun simctl uninstall failed: Uninstall failed", stdout,
      "should surface simctl's stderr",
    )
    self.assertEqual(
      step_output, f"udid={self.CREATED_UDID}\n",
      "should output the UDID so the booted device can still be shut down",
    )

  # MARK: 关掉用不上的系统服务

  IOS_27_ENVIRONMENT = {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "27"}
  IOS_27_DEVICES = {
    IOS_27_0: [{"name": "CI Phone", "udid": EXISTING_UDID, "isAvailable": True}],
  }

  def test_services_are_left_alone_by_default(self):
    for value in [None, "", "false"]:
      with self.subTest(value=value):
        environment = dict(self.IOS_27_ENVIRONMENT)
        if value is not None:
          environment["DISABLE_UNNEEDED_SERVICES"] = value
        exit_code, _, stdout, _ = self.run_main(environment, self.IOS_27_DEVICES)

        self.assertEqual(exit_code, 0, "preparing without the switch should succeed")
        self.assertIsNone(
          self.disabled_services(self.EXISTING_UDID), "should not write any launchd settings",
        )
        self.assertNotIn("services", stdout, "should not mention services at all")

  def test_services_are_disabled_without_booting(self):
    exit_code, _, _, _ = self.run_main(
      {**self.IOS_27_ENVIRONMENT, "DISABLE_UNNEEDED_SERVICES": "true"}, self.IOS_27_DEVICES,
    )

    self.assertEqual(exit_code, 0, "disabling services should succeed")
    self.assertEqual(
      self.disabled_services(self.EXISTING_UDID), set(UNNEEDED_SERVICE_LABELS),
      "should be ready for whoever boots the device later",
    )
    self.assertEqual(
      self.device_events, [("shutdown", self.EXISTING_UDID)], "should not boot the device itself",
    )

  def test_services_are_disabled_before_new_device_boots(self):
    exit_code, _, _, _ = self.run_main(
      {
        **self.IOS_27_ENVIRONMENT, "UNINSTALL": "com.example.app",
        "DISABLE_UNNEEDED_SERVICES": "True",
      },
      existing_devices={},
    )

    self.assertEqual(exit_code, 0, "disabling services on a new device should succeed")
    self.assertEqual(
      self.disabled_at_boot, set(UNNEEDED_SERVICE_LABELS),
      "services must already be disabled when the device boots",
    )

  def test_services_are_restored_when_switched_off(self):
    self.run_main(
      {**self.IOS_27_ENVIRONMENT, "DISABLE_UNNEEDED_SERVICES": "true"}, self.IOS_27_DEVICES,
    )
    self.assertIn(
      "com.apple.homed", self.disabled_services(self.EXISTING_UDID),
      "baseline: services are disabled",
    )

    exit_code, _, stdout, _ = self.run_main(
      {**self.IOS_27_ENVIRONMENT, "UNINSTALL": "com.example.app"}, self.IOS_27_DEVICES,
    )

    self.assertEqual(exit_code, 0, "restoring services should succeed")
    self.assertEqual(self.disabled_at_boot, set(), "all services should be back before booting")
    self.assertIn("Restored", stdout, "should say that services were restored")

  def test_services_are_not_disabled_on_unverified_runtime(self):
    exit_code, _, stdout, _ = self.run_main(
      {
        "DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16", "IOS_VERSION": "18",
        "DISABLE_UNNEEDED_SERVICES": "true",
      },
      existing_devices={},
    )

    self.assertEqual(exit_code, 0, "the switch should be harmless on other runtimes")
    self.assertIsNone(self.disabled_services(self.CREATED_UDID), "should not write any settings")
    self.assertIn("only verified on iOS 27", stdout, "should explain why it was skipped")

  def test_unreadable_service_settings_only_warn(self):
    directory = self.settings_root / self.EXISTING_UDID
    directory.mkdir()
    (directory / launchd_settings.SETTINGS_FILE_NAME).write_bytes(b"garbage")

    exit_code, step_output, stdout, _ = self.run_main(
      {**self.IOS_27_ENVIRONMENT, "DISABLE_UNNEEDED_SERVICES": "true"}, self.IOS_27_DEVICES,
    )

    self.assertEqual(exit_code, 0, "tests can still run on a device with all services")
    self.assertEqual(step_output, f"udid={self.EXISTING_UDID}\n", "should still output the UDID")
    self.assertIn("::warning::", stdout, "should warn that services were not disabled")

  def test_invalid_switch_value_fails_before_calling_simctl(self):
    exit_code, _, stdout, _ = self.run_main(
      {**self.IOS_27_ENVIRONMENT, "DISABLE_UNNEEDED_SERVICES": "yes"}, self.IOS_27_DEVICES,
    )

    self.assertEqual(exit_code, 1, "a misspelled value should fail instead of being ignored")
    self.assertIn("must be 'true' or 'false'", stdout, "should name the accepted values")
    self.assertEqual(self.simctl_calls, [], "should not call simctl with invalid inputs")

  def test_empty_ios_version_creates_on_highest_supporting_runtime(self):
    exit_code, _, _, _ = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16"}, existing_devices={},
    )

    self.assertEqual(exit_code, 0, "creating a device without ios-version should succeed")
    self.assertIn(
      ("create", "CI Phone", "iPhone 16", IOS_27_0), self.simctl_calls,
      "should create on the highest runtime supporting iPhone 16",
    )

  def test_missing_name_or_device_type_fails_before_calling_simctl(self):
    for environment, expected_error in [
      ({"DEVICE_TYPE": "iPhone 16"}, "::error::name is required"),
      ({"DEVICE_NAME": "CI Phone"}, "::error::device-type is required"),
    ]:
      with self.subTest(environment=environment):
        exit_code, step_output, stdout, _ = self.run_main(environment, existing_devices={})

        self.assertEqual(exit_code, 1, "a missing required input should fail")
        self.assertIn(expected_error, stdout, "should name the missing input")
        self.assertEqual(self.simctl_calls, [], "should not call simctl with invalid inputs")
        self.assertEqual(step_output, "", "should not output a UDID on failure")

  def test_missing_runtime_fails_without_output(self):
    exit_code, step_output, stdout, _ = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 99", "IOS_VERSION": "18"},
      existing_devices={},
    )

    self.assertEqual(exit_code, 1, "an unsupported device type should fail")
    self.assertIn(
      "::error::No available iOS 18 runtime supports iPhone 99", stdout,
      "should explain which runtime is missing",
    )
    self.assertEqual(step_output, "", "should not output a UDID on failure")

  def test_simctl_failure_fails_without_output(self):
    create_error = subprocess.CalledProcessError(
      returncode=1, cmd=["xcrun", "simctl", "create"], stderr="Incompatible device\n",
    )

    exit_code, step_output, stdout, _ = self.run_main(
      {"DEVICE_NAME": "CI Phone", "DEVICE_TYPE": "iPhone 16"},
      existing_devices={}, create_error=create_error,
    )

    self.assertEqual(exit_code, 1, "a failing simctl call should fail the step")
    self.assertIn(
      "::error::xcrun simctl create failed: Incompatible device", stdout,
      "should surface simctl's stderr",
    )
    self.assertEqual(step_output, "", "should not output a UDID on failure")


if __name__ == "__main__":
  unittest.main()
