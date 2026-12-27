"""在模拟器的 launchd 设置里关掉系统服务，以及把关掉的恢复回来。

模拟器开机时读 disabled.plist（服务标签 → 是否禁用），`launchctl disable` 改的也是它。
所以要在设备关机时写，下一次开机就生效；开机后再写，这一次不生效。
`simctl boot --disabledJob` 看起来能做同样的事，但在 iOS 27.3 上实测无效。

设备会一直复用，文件里还有系统和别人写的条目，所以每改一条就把「改之前的值」记到旁边的记录文件里：
- 恢复时只动记录过的条目，放回原来的值，其他内容不碰
- 记录跟 disabled.plist 放在同一个目录：两个文件一起留下或一起消失，不会对不上
- 没有记录文件，就说明本 action 没在这台设备上关过服务
"""

from __future__ import annotations

import json
import os
import plistlib
from pathlib import Path
from typing import Collection, Optional
from xml.parsers.expat import ExpatError

SETTINGS_FILE_NAME = "disabled.plist"
RECORD_FILE_NAME = "disabled-by-xcode-actions.json"


def settings_directory(udid: str) -> Path:
  """设备的 launchd 设置所在目录。它不在设备自己的数据目录里，克隆出来的设备不带这份设置。"""
  return Path(f"/private/var/tmp/com.apple.CoreSimulator.SimDevice.{udid}")


def disable_services(directory: Path, labels: Collection[str]) -> list[str]:
  """关掉 labels 里还没关的服务，返回这次关掉的。原本就关着的不记录：那是别人关的，不归这里恢复。"""
  settings = _read_settings(directory)
  newly_disabled = [label for label in labels if settings.get(label) is not True]
  if not newly_disabled:
    return []

  original_values = _read_record(directory)
  for label in newly_disabled:
    original_values[label] = settings.get(label)
    settings[label] = True

  # 从没开过机的设备还没有这个目录。权限和 CoreSimulator 自己建的一致。
  directory.mkdir(mode=0o700, parents=True, exist_ok=True)
  # 先写记录：中途被取消时，宁可多记几条没关成的，也不能留下关了却没记录的服务。
  _write_record(directory, original_values)
  _write_settings(directory, settings)
  return newly_disabled


def restore_services(directory: Path, keep: Collection[str] = ()) -> list[str]:
  """恢复以前由 disable_services 关掉、且不在 keep 里的服务，返回这次恢复的。"""
  original_values = _read_record(directory)
  no_longer_wanted = [label for label in original_values if label not in keep]
  if not no_longer_wanted:
    return []

  settings = _read_settings(directory)
  restored = []
  for label in no_longer_wanted:
    original_value = original_values.pop(label)
    if settings.get(label) is not True:
      continue  # 关掉之后又被别人打开了，以别人的为准
    if original_value is None:
      del settings[label]
    else:
      settings[label] = original_value
    restored.append(label)

  # 后写记录：中途被取消时记录还在，下一次接着恢复。
  if restored:
    _write_settings(directory, settings)
  _write_record(directory, original_values)
  return restored


def _read_settings(directory: Path) -> dict[str, bool]:
  """读 disabled.plist，不存在时返回空字典；内容不认识就报 ValueError，免得把它覆盖掉。"""
  path = directory / SETTINGS_FILE_NAME
  try:
    settings = plistlib.loads(path.read_bytes())
  except FileNotFoundError:
    return {}
  except (plistlib.InvalidFileException, ExpatError) as error:
    raise ValueError(f"{path} is not a valid property list") from error
  if not isinstance(settings, dict):
    raise ValueError(f"{path} is not a dictionary")
  return settings


def _write_settings(directory: Path, settings: dict[str, bool]) -> None:
  _write_atomically(directory / SETTINGS_FILE_NAME, plistlib.dumps(settings))


def _read_record(directory: Path) -> dict[str, Optional[bool]]:
  """读记录：服务标签 → 关掉之前的值，None 表示原来没有这一条。"""
  try:
    return json.loads((directory / RECORD_FILE_NAME).read_text(encoding="utf-8"))
  except FileNotFoundError:
    return {}


def _write_record(directory: Path, original_values: dict[str, Optional[bool]]) -> None:
  """写记录；没有要记的就删掉文件，设备回到本 action 没动过的样子。"""
  path = directory / RECORD_FILE_NAME
  if original_values:
    content = json.dumps(original_values, indent=2, sort_keys=True) + "\n"
    _write_atomically(path, content.encode("utf-8"))
  else:
    path.unlink(missing_ok=True)


def _write_atomically(path: Path, content: bytes) -> None:
  """先写临时文件再改名，中途被杀也不会留下写了一半的文件。"""
  temporary_path = path.with_name(path.name + ".tmp")
  temporary_path.write_bytes(content)
  os.replace(temporary_path, path)
