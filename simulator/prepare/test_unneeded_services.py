"""名单本身的检查：防止把已知不能关的服务加回来。"""

import unittest

from unneeded_services import UNNEEDED_SERVICE_LABELS, UNNEEDED_SERVICES, is_verified

# 关掉会出问题的服务，原因见 unneeded_services.py 开头的说明。
REQUIRED_SERVICES = [
  "sleepd", "navd", "remindd", "calaccessd", "gamed", "nanoregistryd", "carkitd", "itunesstored",
]


class UnneededServicesTests(unittest.TestCase):
  def test_does_not_list_services_known_to_be_required(self):
    self.assertIn("homed", UNNEEDED_SERVICES, "baseline: the list uses names without a prefix")
    for name in REQUIRED_SERVICES:
      with self.subTest(name=name):
        self.assertNotIn(name, UNNEEDED_SERVICES, f"{name} must stay enabled, see the notes")

  def test_labels_are_complete_and_unique(self):
    self.assertIn("com.apple.homed", UNNEEDED_SERVICE_LABELS, "labels need the com.apple. prefix")
    self.assertEqual(
      len(set(UNNEEDED_SERVICE_LABELS)), len(UNNEEDED_SERVICE_LABELS), "found a duplicate service",
    )

  def test_is_verified_on_ios_27_only(self):
    prefix = "com.apple.CoreSimulator.SimRuntime."
    for runtime, expected in [
      ("iOS-27-0", True), ("iOS-27-3", True), ("iOS-26-5", False), ("iOS-18-6", False),
      ("tvOS-27-2", False),
    ]:
      with self.subTest(runtime=runtime):
        self.assertEqual(is_verified(prefix + runtime), expected, f"wrong answer for {runtime}")


if __name__ == "__main__":
  unittest.main()
