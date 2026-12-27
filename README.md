# xcode-actions

Xcode 项目 CI 里反复出现的几段脚本，收成可复用的 GitHub Action。

| Action | 作用 |
| --- | --- |
| [`simulator/prepare`](simulator/prepare) | 按名字找到或创建一台 iOS 模拟器，输出 UDID；可顺带卸载 App、关掉测试用不上的系统服务 |
| [`simulator/shutdown`](simulator/shutdown) | 按 UDID 关闭模拟器，永不失败 |
| [`junit-report`](junit-report) | 把 `.xcresult` 或 Swift Testing 事件流转成 JUnit XML 并发布为 check run |
| [`s3-upload`](s3-upload) | 把一个目录上传到 S3 兼容存储（Cloudflare R2、AWS S3），只用系统自带的 curl 签名 |

都是 composite action。composite action 的步骤不支持 `timeout-minutes`，也没有 `post` 钩子，
所以**超时、`continue-on-error` 和收尾的 `if: always()` 要写在调用方**——下面的示例都写全了，照抄即可。

## simulator/prepare

```yaml
- name: Prepare Simulator
  id: simulator
  timeout-minutes: 10
  uses: waylybaye/xcode-actions/simulator/prepare@v1
  with:
    name: CI iPhone 17
    device-type: iPhone 17
    ios-version: '27'
    uninstall: com.example.app
    disable-unneeded-services: 'true'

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
| `uninstall` | 否 | 要卸载的 App 的 bundle identifier，多个用空格或换行隔开。传了就会启动设备，结束时保持开机 |
| `disable-unneeded-services` | 否 | `'true'` 时在开机前关掉测试用不上的系统服务，省内存和 CPU；默认 `'false'`。只对 iOS 27 生效 |

**放在编译之后、测试之前。** 传了 `uninstall` 时这一步会启动模拟器，放在编译前面，模拟器会一直占着内存和编译抢。

| 输出 | 说明 |
| --- | --- |
| `udid` | 模拟器 UDID |

行为：

- 取「支持该型号的最高版本 runtime」。新机型发布时会有只含新机型的专用 runtime，
  直接取最高版本会在 `simctl create` 时报 `Incompatible device`，所以按型号过滤。
- 同名设备已存在就复用（先关一次），不存在才新建。**不删除设备**。
- 不传 `uninstall`：结束时设备处于 Shutdown 状态，boot 交给 `xcodebuild` 或调用方自己的步骤。
- 传了 `uninstall`：启动设备并等它启动完成，再逐个卸载，结束时设备保持 Booted，直接接测试即可。
  设备上没有这个 App 也算成功。启动时间算在这一步里，机器忙时可能要好几分钟，超时别设太短。
- 找不到可用 runtime 时报错退出，不会自动下载 runtime。

设备名怎么起完全由调用方决定，action 不做任何假设。名字相同就是同一台设备，所以可能同时跑的 job
要用不同的名字——例如一台机器上有多个 self-hosted runner 时，把 runner 名带进去：

```yaml
name: iPhone 17 (${{ runner.name }})
```

### 为什么要卸载

设备是复用的，`xcodebuild test` 又是覆盖安装，App 的 UserDefaults 和文件会一直留到下一次测试，
测试结果就可能取决于之前跑过什么。卸载会删掉 App 自己的数据；钥匙串、相册和系统设置不受影响，需要的话由测试自己清理。

不用 `simctl erase`：它连系统已下载的资源（如文字识别、语言模型）一起清掉，之后的首次测试会慢很多。

### 关掉用不上的系统服务

模拟器每次开机都会启动 Siri、健康、家庭、广告、壁纸等服务，测试用不上，却占内存、抢 CPU。
`disable-unneeded-services: 'true'` 会在开机前关掉它们，名单和不能关的服务见
[`unneeded_services.py`](simulator/prepare/unneeded_services.py)。

- **测试要用到这些服务时别打开**，例如 HealthKit、HomeKit、Siri、天气、屏幕使用时间。
- 只对 iOS 27 的 runtime 生效，其他版本跳过，日志里会说明：iOS 26.5 上关掉同一批服务，快捷指令会反复崩溃重启。
- 不传 `uninstall` 也有效：设置在这一步写好，谁启动设备都会读到。
- 可以随时关掉：不传或传 `'false'` 时，以前由它关掉的服务会恢复；名单以后去掉某个服务也一样。
  它只动自己写过的条目，系统或别人改过的设置不受影响。
- 设置跟着 UDID 走，**克隆出来的设备不带**：`xcodebuild` 用多个 worker 并行测试时会克隆设备，克隆体上的服务一个不少。
  只有一个 worker（`-parallel-testing-worker-count 1`）时直接用原设备，照常生效。
- 名字相同就是同一台设备：几个 workflow 共用一台时，这个参数要写成一样的，否则服务会来回关掉、恢复。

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

## s3-upload

```yaml
- name: Upload Screenshots
  id: upload
  timeout-minutes: 5
  uses: waylybaye/xcode-actions/s3-upload@v1
  with:
    source-dir: screenshots
    bucket: ${{ secrets.R2_BUCKET }}
    endpoint: ${{ secrets.R2_ENDPOINT }}
    access-key-id: ${{ secrets.R2_ACCESS_ID }}
    secret-access-key: ${{ secrets.R2_ACCESS_KEY }}

# 文件 screenshots/a/b.png 的公开地址：<R2 公开域名>/<prefix>/a/b.png
- run: echo "${{ secrets.R2_PUBLIC_URL }}/${{ steps.upload.outputs.prefix }}/a/b.png"
```

| 输入 | 必填 | 说明 |
| --- | --- | --- |
| `source-dir` | 是 | 要上传的目录，下面所有文件都传，key 保留相对这个目录的路径 |
| `bucket` | 是 | bucket 名 |
| `endpoint` | 是 | 不含 bucket 的地址，如 `https://<account-id>.r2.cloudflarestorage.com` |
| `access-key-id` | 是 | Access Key ID |
| `secret-access-key` | 是 | Secret Access Key |
| `region` | 否 | 签名用的区域，默认 `auto`（R2 的写法）；AWS S3 填 bucket 所在区域 |
| `prefix` | 否 | 对象 key 的前缀；留空则用一个随机 UUID |

| 输出 | 说明 |
| --- | --- |
| `prefix` | 实际用的前缀。`<source-dir>/a/b.png` 存为 `<prefix>/a/b.png` |

为什么不用现成的第三方上传 action：它们要拿到存储密钥，打包的依赖（往往是整个 AWS SDK）随版本一起换。
这里签名交给 runner 自带的 `curl --aws-sigv4`，脚本只有一个文件，看得完：

- 只用 `curl`（8 及以上，要认调用方给的 `x-amz-content-sha256`；已在 macOS 自带的 8.14 上实测）、`jq`、`shasum`。
  macOS 15 起系统自带全部三个；Ubuntu 24.04 runner 也都有
- 密钥经 stdin 交给 curl，不出现在进程参数里（同一台 self-hosted runner 上 `ps` 看得到别的进程的参数）；
  写进 curl 配置前转义 `\` 和 `"`，否则含这两个字符的密钥会被读错
- 带 `--globoff`：curl 默认把上传文件的路径当 glob 展开，文件名里的 `[1-2]`、`{a,b}` 会让它找不到文件
- `x-amz-content-sha256` 填文件的真实哈希，存储端会校验，传坏了直接拒收
- 每个文件最多试 3 次，**成败只看 HTTP 状态码**：macOS 自带的 curl 8.14 带上 `--retry` 时，
  连接被拒也返回 0，所以不能靠 curl 的退出码
- 不设 ACL。R2 本来就不支持 ACL，公开访问靠 bucket 的公开域名；AWS S3 要公开读请用 bucket policy

从 `shallwefootball/upload-s3-action` 迁过来：输入改成连字符写法（`aws_key_id` → `access-key-id`，
`aws_secret_access_key` → `secret-access-key`，`aws_bucket` → `bucket`，`source_dir` → `source-dir`），
输出 `object_key` 改叫 `prefix`，含义相同。

## 开发

```bash
python3 -m unittest discover -s simulator/prepare -v
```

```bash
swift test --package-path junit-report/TestReporter
```

```bash
python3 -m unittest discover -s s3-upload -v
```

s3-upload 的测试对着本地的假 S3（[`fake_s3.py`](s3-upload/fake_s3.py)）真跑脚本：假 S3 用标准库独立验签，
验签器本身先用 AWS 文档的官方示例校验。脚本固定用 `/bin/bash` 跑，C 和 UTF-8 两种 locale 都跑一遍。

`simulator/prepare/prepare.py` 可以脱离 CI 直接跑（会真的创建一台模拟器）：

```bash
DEVICE_NAME="Local iPhone 17" DEVICE_TYPE="iPhone 17" python3 simulator/prepare/prepare.py
```
