# xcode-actions

Xcode 项目 CI 里反复出现的几段脚本，收成可复用的 GitHub Action。

| Action | 作用 |
| --- | --- |
| [`simulator/prepare`](simulator/prepare) | 按名字找到或创建一台 iOS 模拟器，输出 UDID |
| [`simulator/shutdown`](simulator/shutdown) | 按 UDID 关闭模拟器，永不失败 |
| [`junit-report`](junit-report) | 把 `.xcresult` 或 Swift Testing 事件流转成 JUnit XML 并发布为 check run |

都是 composite action。composite action 的步骤不支持 `timeout-minutes`，也没有 `post` 钩子，
所以**超时、`continue-on-error` 和收尾的 `if: always()` 要写在调用方**——下面的示例都写全了，照抄即可。

## simulator/prepare

```yaml
- name: Prepare Simulator
  id: simulator
  timeout-minutes: 5
  uses: waylybaye/xcode-actions/simulator/prepare@v1
  with:
    name: CI iPhone 17
    device-type: iPhone 17
    ios-version: '18'

- name: Test
  run: |
    xcodebuild test-without-building \
      -destination "platform=iOS Simulator,id=${{ steps.simulator.outputs.udid }}" ...
```

| 输入 | 必填 | 说明 |
| --- | --- | --- |
| `name` | 是 | 设备名。该名字在选中的 runtime 下已有设备就复用，没有才新建 |
| `device-type` | 是 | 型号名，如 `iPhone 17`（`xcrun simctl list devicetypes` 里的名字） |
| `ios-version` | 否 | iOS 大版本，如 `18`；留空则在所有已装的 iOS runtime 里找 |

| 输出 | 说明 |
| --- | --- |
| `udid` | 模拟器 UDID |

行为：

- 取「支持该型号的最高版本 runtime」。新机型发布时会有只含新机型的专用 runtime，
  直接取最高版本会在 `simctl create` 时报 `Incompatible device`，所以按型号过滤。
- 同名设备已存在就复用，不存在才新建。结束时设备保证处于 Shutdown 状态（复用的会先关一次）。
  **不 boot、不删除**：boot 交给 `xcodebuild` 或调用方自己的步骤。
- 找不到可用 runtime 时报错退出，不会自动下载 runtime。

设备名怎么起完全由调用方决定，action 不做任何假设。名字相同就是同一台设备，所以可能同时跑的 job
要用不同的名字——例如一台机器上有多个 self-hosted runner 时，把 runner 名带进去：

```yaml
name: iPhone 17 (${{ runner.name }})
```

## simulator/shutdown

```yaml
- name: Shutdown Simulator
  if: always()
  continue-on-error: true
  timeout-minutes: 3
  uses: waylybaye/xcode-actions/simulator/shutdown@v1
  with:
    udid: ${{ steps.simulator.outputs.udid }}
```

模拟器由 CoreSimulatorService（launchd）托管，不是 job 的子进程，job 结束时不会被一并清掉；
不关的话设备连同被测 app 一直挂在后台吃内存。成功、失败、超时、取消都该关，所以用 `if: always()`。

- `udid` 为空（prepare 没跑到或失败）时直接跳过，不需要再写 `&& steps.simulator.outputs.udid != ''`。
- 机器忙时 shutdown 可能很慢，建议保留 `continue-on-error` 与超时，别让它把已通过的 job 标红。

## junit-report

```yaml
permissions:
  checks: write

steps:
  # xcodebuild 的结果包（仅 macOS）
  - name: Test Report
    if: failure()
    uses: waylybaye/xcode-actions/junit-report@v1
    with:
      name: iOS Simulator Test Report
      xcresult: testResults.xcresult

  # swift test 的事件流（macOS / Linux）
  - name: Test Report
    if: ${{ !cancelled() }}
    uses: waylybaye/xcode-actions/junit-report@v1
    with:
      name: Package Test Results
      events-json: .build/test-results/events.json
```

| 输入 | 必填 | 说明 |
| --- | --- | --- |
| `name` | 是 | check run 的名字 |
| `xcresult` | 二选一 | `xcodebuild test` 产出的 `.xcresult` 路径 |
| `events-json` | 二选一 | `swift test --experimental-event-stream-output` 产出的事件流文件，每行一个路径 |
| `output` | 否 | JUnit XML 的输出路径，默认 `junit-report.xml` |

| 输出 | 说明 |
| --- | --- |
| `report` | 生成的 JUnit XML 路径 |

行为：

- 转换由本仓库自带的 [`TestReporter`](junit-report/TestReporter) 完成，发布用
  [`dorny/test-reporter`](https://github.com/dorny/test-reporter)（`java-junit`，有失败用例时本步骤失败）。
- TestReporter 在运行时从源码编译，二进制按源码指纹缓存在
  `~/Library/Caches/xcode-actions/test-reporter/`（Linux 为 `~/.cache/...`）。
  home 目录跨 job 保留的机器上只有首次和 action 升级后需要编译；每次都是全新环境的机器每次都要编译（约 20 秒）。
- 需要 runner 上有 Swift 6.2 及以上的工具链。
- 传 `xcresult` 时，失败用例上挂着的崩溃日志（`.ips`）会写进报告。被测进程崩溃时结果包里的失败信息只有一句
  `Crash: <进程名>`；报告会在 failure 的 `message` 后追加一行摘要（异常类型、信号，以及崩溃线程里第一个带源码位置的栈帧），
  正文里附上崩溃线程的前 25 个栈帧：

  ```text
  Crash: SampleApp
  EXC_BREAKPOINT (SIGTRAP) in Sidebar.body.getter (Sidebar.swift:42)

  Crash log: EXC_BREAKPOINT (SIGTRAP)
  Crashed thread:
    0  libswiftCore.dylib  _assertionFailure(_:_:file:line:flags:)
    1  SwiftUICore  EnvironmentObject.wrappedValue.getter
    2  SampleApp.debug.dylib  Sidebar.body.getter (Sidebar.swift:42)
  ```

  崩溃日志由 `xcresulttool export attachments` 导出，尽力而为：结果包里没有崩溃日志、或导出失败时，报告与不带这项功能时完全一样。
  崩溃日志里若带进程留下的说明文字（`asi` 字段）会一并写出；实测 iOS 模拟器上的崩溃日志没带 `Fatal error: …` 这类文字，能拿到的是异常与调用栈。

## 开发

```bash
python3 -m unittest discover -s simulator/prepare -v
```

```bash
swift test --package-path junit-report/TestReporter
```

`simulator/prepare/prepare.py` 可以脱离 CI 直接跑（会真的创建一台模拟器）：

```bash
DEVICE_NAME="Local iPhone 17" DEVICE_TYPE="iPhone 17" python3 simulator/prepare/prepare.py
```
