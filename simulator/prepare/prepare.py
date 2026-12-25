#!/usr/bin/env python3
"""找到或创建一台按名字标识的 iOS 模拟器，并把它的 UDID 写入 step output。

约定：
- 设备由「名字 + runtime」唯一确定。同名设备已存在就复用，不存在才新建，跑完不删除。
- 名字由调用方决定，本脚本不关心它怎么起：要不要按机器、按仓库、按用途区分，都是调用方的事。
- 复用的设备会先 shutdown 一次，清掉上一个 job 可能留下的运行状态。
- 不传 UNINSTALL 时，结束时设备保证处于 Shutdown 状态。
- 传了 UNINSTALL 时，会启动设备、等它启动完成再逐个卸载，结束时设备保持 Booted，可直接接测试。
  simctl uninstall 只能对已启动的设备用，所以「卸载」必然包含「启动并等待」。

输入全部来自环境变量（由 action.yml 传入）：
  DEVICE_NAME  设备名（必填）
  DEVICE_TYPE  型号名，如 "iPhone 17"（必填）
  IOS_VERSION  iOS 大版本，如 "18"；留空表示不限大版本
  UNINSTALL    要卸载的 App 的 bundle identifier，多个用空格或换行隔开；留空表示不卸载、不启动
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from typing import Optional


def version_key(version: str) -> list[int]:
  """把 "18.10" 这样的版本号变成可比较的整数列表，避免按字符串比较时 18.10 < 18.9。"""
  return [int(part) for part in version.split(".")]


def select_runtime(runtimes: list[dict], device_type: str, major_version: str) -> Optional[str]:
  """返回支持该型号的最高版本 iOS runtime 的 identifier，找不到返回 None。

  必须按 supportedDeviceTypes 过滤：新机型发布时会有只含新机型的专用 runtime，
  直接取最高版本会在 simctl create 时报 Incompatible device。
  major_version 为空时不限大版本。
  """
  candidates = [
    runtime
    for runtime in runtimes
    if runtime.get("platform") == "iOS"
    and runtime.get("isAvailable")
    and (not major_version or runtime["version"].split(".")[0] == major_version)
    and any(
      supported.get("name") == device_type
      for supported in runtime.get("supportedDeviceTypes", [])
    )
  ]
  if not candidates:
    return None
  newest = max(candidates, key=lambda runtime: version_key(runtime["version"]))
  return newest["identifier"]


def find_device(devices_by_runtime: dict, runtime_identifier: str, device_name: str) -> Optional[str]:
  """在指定 runtime 下按名字找一台可用设备，返回 UDID，找不到返回 None。"""
  for device in devices_by_runtime.get(runtime_identifier, []):
    if device.get("name") == device_name and device.get("isAvailable"):
      return device["udid"]
  return None


def run_simctl(*arguments: str) -> str:
  """执行 xcrun simctl 并返回 stdout；失败时抛 CalledProcessError（stderr 在异常里）。"""
  completed = subprocess.run(
    ["xcrun", "simctl", *arguments],
    check=True,
    capture_output=True,
    text=True,
  )
  return completed.stdout


def shutdown_quietly(udid: str) -> None:
  """关闭设备；已是 Shutdown 状态时 simctl 会报错，忽略即可。"""
  subprocess.run(
    ["xcrun", "simctl", "shutdown", udid],
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    check=False,
  )


def boot_and_wait(udid: str) -> None:
  """启动设备并等到启动完成；失败时抛 CalledProcessError。

  不捕获输出：启动可能很慢，进度直接写进日志，步骤超时被杀时才看得出卡在哪一步。
  """
  subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)


def write_output(name: str, value: str) -> None:
  """写 step output；不在 GitHub Actions 里（本地调试）时打印到 stdout。"""
  output_path = os.environ.get("GITHUB_OUTPUT")
  if output_path:
    with open(output_path, "a", encoding="utf-8") as output_file:
      output_file.write(f"{name}={value}\n")
  else:
    print(f"{name}={value}")


def fail(message: str) -> int:
  print(f"::error::{message}")
  return 1


def main() -> int:
  device_name = os.environ.get("DEVICE_NAME", "").strip()
  device_type = os.environ.get("DEVICE_TYPE", "").strip()
  major_version = os.environ.get("IOS_VERSION", "").strip()
  apps_to_uninstall = os.environ.get("UNINSTALL", "").split()

  if not device_name:
    return fail("name is required")
  if not device_type:
    return fail("device-type is required")

  try:
    runtimes = json.loads(run_simctl("list", "runtimes", "--json"))["runtimes"]
    runtime_identifier = select_runtime(runtimes, device_type, major_version)
    if runtime_identifier is None:
      version_label = f"iOS {major_version}" if major_version else "iOS"
      return fail(f"No available {version_label} runtime supports {device_type}")

    devices_by_runtime = json.loads(run_simctl("list", "devices", "--json"))["devices"]
    udid = find_device(devices_by_runtime, runtime_identifier, device_name)
    if udid is None:
      udid = run_simctl("create", device_name, device_type, runtime_identifier).strip()
      print(f"Created {device_name} ({udid}) on {runtime_identifier}")
    else:
      print(f"Reusing {device_name} ({udid}) on {runtime_identifier}")
      shutdown_quietly(udid)

    # 先输出 UDID 再启动：启动或卸载失败时，调用方的收尾步骤仍拿得到 UDID 去关机。
    write_output("udid", udid)

    if apps_to_uninstall:
      # flush：子进程直接写 stdout，不先刷出去，日志里这行会排到启动进度后面。
      print(f"Booting {device_name} to uninstall {', '.join(apps_to_uninstall)}", flush=True)
      boot_and_wait(udid)
      for bundle_identifier in apps_to_uninstall:
        # 设备上没有这个 App 时 simctl 同样以 0 退出，不用先查。
        run_simctl("uninstall", udid, bundle_identifier)
  except subprocess.CalledProcessError as error:
    command = " ".join(error.cmd)
    return fail(f"{command} failed: {(error.stderr or '').strip()}")

  return 0


if __name__ == "__main__":
  sys.exit(main())
