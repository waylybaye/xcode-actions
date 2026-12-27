"""模拟器里测试用不上的系统服务名单（参数 disable-unneeded-services 用）。

这些服务每次开机都会启动，占内存、抢 CPU。这里只放名单，怎么关、怎么恢复见 launchd_settings.py。
从名单里删掉一个服务后，已经关掉它的设备会在下一次 prepare 时自动恢复，不用另外处理。

⚠️ 往名单里加服务之前，要实测开机几次并看日志：有的服务一关，别的进程就会每秒重试几千次，反而更费 CPU；
有的会让 `simctl bootstatus` 永远等不到开机完成。已知不能关的：
- sleepd：SpringBoard 和 mobiletimerd 不停重试
- navd：地图小组件不停重试
- remindd、calaccessd：App 读写提醒事项和日历要靠它们，关掉后 EventKit 的测试会失败
- gamed：关掉后，界面测试每次启动 App 多等约 10 秒
- nanoregistryd、carkitd、itunesstored 这一类手表、车载、媒体服务：开机完成不了
"""

from __future__ import annotations

# 服务名，不带 com.apple. 前缀。
UNNEEDED_SERVICES = [
  # Siri
  "assistantd", "assistant_service", "assistant_cdmd", "siri.context.service", "siriinferenced",
  "siriknowledged", "sirittsd", "corespeechd", "voicebankingd", "parsecd", "parsec-fbf",
  # 智能建议、照片分析
  "intelligencecontextd", "intelligenceflowd", "generativeexperiencesd", "textunderstandingd",
  "suggestd", "spotlightknowledged.updater", "mediaanalysisd", "photoanalysisd", "avatarsd",
  # 健康、家庭、查找、天气、邮件
  "healthd", "fitnesscoachingd", "fitnessintelligenced", "homed", "homeeventsd",
  "findmy.findmylocated", "weatherd", "financed", "Maps.mapssyncd", "email.maild",
  "icloudmailagent",
  # 屏幕使用时间、家人共享、Safari 书签
  "ScreenTimeAgent", "ScreenTimeSettingsAgent", "UsageTrackingAgent", "FamilyControlsAgent",
  "ManagedSettingsAgent", "familycircled", "SafariBookmarksSyncAgent",
  "WebBookmarks.webbookmarksd",
  # 广告、实验、社交、附近设备
  "amsengagementd", "ap.adprivacyd", "ap.promotedcontentd", "triald", "geoanalyticsd",
  "jetpackassetd", "peopled", "sociallayerd", "rapportd", "coreidvd", "ind", "followupd",
  "routined",
  # 壁纸：不停往设备里写快照，从不清理，一台设备能堆到几个 GB。关掉后主屏幕背景可能是纯黑，小组件照常
  "PosterBoard",
]

# launchd 认的完整服务标签。
UNNEEDED_SERVICE_LABELS = [f"com.apple.{name}" for name in UNNEEDED_SERVICES]


def is_verified(runtime_identifier: str) -> bool:
  """名单是否在这个 runtime 上实测过。

  目前只有 iOS 27：iOS 26.5 上关掉同一批服务，快捷指令会反复崩溃重启，没有省下 CPU。
  """
  return ".iOS-27-" in runtime_identifier
