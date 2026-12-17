#!/usr/bin/env bash
#
# 把测试结果转成 JUnit XML：按需编译本目录自带的 TestReporter，再用它转换。
#
# 输入（环境变量，由 action.yml 传入）：
#   XCRESULT     .xcresult 结果包路径（xcodebuild test 的产物）。失败用例上挂着的崩溃日志会一并写进报告
#   EVENTS_JSON  Swift Testing 事件流文件（swift test --experimental-event-stream-output），每行一个路径
#   OUTPUT       JUnit XML 输出路径
# XCRESULT 与 EVENTS_JSON 二选一。
#
# TestReporter 从源码编译而不是下载预编译产物：调用方引用浮动的 @v1 时，源码与二进制天然同版本，
# 不需要另一套版本对应关系。编好的二进制按源码指纹缓存在 home 下，源码没变就直接复用。

set -euo pipefail

action_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
package_directory="$action_directory/TestReporter"

fail() {
  echo "::error::$1"
  exit 1
}

# 二进制缓存的根目录，跨 job 保留。
cache_root() {
  if [ "$(uname -s)" = "Darwin" ]; then
    echo "$HOME/Library/Caches/xcode-actions/test-reporter"
  else
    echo "${XDG_CACHE_HOME:-$HOME/.cache}/xcode-actions/test-reporter"
  fi
}

# 源码指纹：Package 清单与全部源文件内容的哈希，用作缓存的 key。
# 按内容而不是时间戳判断：action 目录每个 job 都可能被重新解压，时间戳不可靠。
source_fingerprint() {
  (
    cd "$package_directory"
    find Package.swift Package.resolved Sources -type f -print0 \
      | sort -z \
      | xargs -0 shasum -a 256 \
      | shasum -a 256 \
      | cut -d ' ' -f 1
  )
}

# 确保 TestReporter 已按当前源码编译，把二进制路径写入全局变量 reporter_binary。
#
# 缓存按指纹存放，同一份源码只编一次。并发安全不靠调用方配合：每次编译都用自己的临时构建目录，
# 编完把二进制 mv 进缓存——rename 是原子的，同时编译的两个 job 各写各的，后到的覆盖成相同内容，
# 谁也不会读到写了一半的文件。
build_reporter() {
  local cache scratch staged
  cache="$(cache_root)/$(source_fingerprint)"
  reporter_binary="$cache/test-reporter"

  if [ -x "$reporter_binary" ]; then
    echo "Reusing test-reporter at $reporter_binary"
    return
  fi

  scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/test-reporter-build.XXXXXX")"
  echo "Building test-reporter in $scratch"
  # 依赖版本只认 Package.resolved，不联网解析新版本，也不改写 action 目录里的文件。
  swift build -c release \
    --package-path "$package_directory" \
    --scratch-path "$scratch" \
    --only-use-versions-from-resolved-file \
    --product test-reporter
  [ -x "$scratch/release/test-reporter" ] || fail "test-reporter was not produced in $scratch"

  mkdir -p "$cache"
  staged="$cache/test-reporter.$$"
  cp "$scratch/release/test-reporter" "$staged"
  mv -f "$staged" "$reporter_binary"
  rm -rf "$scratch"
}

# 输入检查放在编译之前：路径写错时立刻报错，不必先等一轮编译。
# 把事件流文件列表写入全局数组 event_files。
validate_inputs() {
  if [ -n "$XCRESULT" ] && [ -n "$EVENTS_JSON" ]; then
    fail "Pass either xcresult or events-json, not both"
  fi
  if [ -z "$XCRESULT" ] && [ -z "$EVENTS_JSON" ]; then
    fail "Pass xcresult or events-json"
  fi
  if [ -n "$XCRESULT" ]; then
    [ -d "$XCRESULT" ] || fail "xcresult bundle not found: $XCRESULT"
    return
  fi

  local line
  event_files=()
  while IFS= read -r line; do
    if [ -n "$line" ]; then
      event_files+=("$line")
    fi
  done <<< "$EVENTS_JSON"
  # 先判空：macOS 自带的 bash 3.2 在 set -u 下展开空数组会报 unbound variable。
  if [ "${#event_files[@]}" -eq 0 ]; then
    fail "events-json contains no file path"
  fi
  for line in "${event_files[@]}"; do
    [ -f "$line" ] || fail "events file not found: $line"
  done
}

# 导出失败用例上挂着的崩溃日志（.ips），把目录写入全局变量 crash_logs_directory。
#
# 被测进程崩溃时，测试结果里只有一句 "Crash: <进程名>"，异常类型和崩溃线程的调用栈在 Xcode
# 挂到该用例上的崩溃日志里。--only-failures 与 --filter 把导出范围收到这些文件：
# 截图、录屏一类的附件可能很大，报告用不上。
#
# 尽力而为：崩溃日志只是给报告加细节。导出失败（比如旧版 xcresulttool 没有这个子命令）时
# crash_logs_directory 留空，报告照常生成，只是不带这些细节。
export_crash_logs() {
  crash_logs_directory="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/test-reporter-crash-logs.XXXXXX")"
  if ! xcrun xcresulttool export attachments \
    --path "$XCRESULT" \
    --output-path "$crash_logs_directory" \
    --only-failures \
    --filter '*.ips' > /dev/null; then
    echo "Could not export crash logs from $XCRESULT, the report will not include them"
    rm -rf "$crash_logs_directory"
    crash_logs_directory=""
  fi
}

convert() {
  mkdir -p "$(dirname "$OUTPUT")"
  if [ -n "$XCRESULT" ]; then
    local crash_log_arguments=()
    export_crash_logs
    if [ -n "$crash_logs_directory" ]; then
      crash_log_arguments=(--attachments "$crash_logs_directory")
    fi
    # 空数组的展开写成 ${array[@]+...}：macOS 自带的 bash 3.2 在 set -u 下直接展开空数组会报 unbound variable。
    xcrun xcresulttool get test-results tests --path "$XCRESULT" \
      | "$reporter_binary" ${crash_log_arguments[@]+"${crash_log_arguments[@]}"} --output "$OUTPUT"
    if [ -n "$crash_logs_directory" ]; then
      rm -rf "$crash_logs_directory"
    fi
  else
    "$reporter_binary" --input-json "${event_files[@]}" --output "$OUTPUT"
  fi
}

XCRESULT="${XCRESULT:-}"
EVENTS_JSON="${EVENTS_JSON:-}"
OUTPUT="${OUTPUT:-junit-report.xml}"

validate_inputs
build_reporter
convert

echo "Wrote JUnit report to $OUTPUT"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "report=$OUTPUT" >> "$GITHUB_OUTPUT"
fi
