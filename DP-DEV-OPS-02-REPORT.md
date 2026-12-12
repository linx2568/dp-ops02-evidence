# DP-DEV-OPS-02 — Safe Python Launcher & Resource Enforcement

**状态：**实现与 12 项验证完成，等待主控验收。未提交、未推送，未开始 Replay / Shadow 页面重构。

- 仓库：`<repo>`
- 分支：`main`，HEAD `af7eaa08c3b99247fe9927ec971bd3ed86daee04`
- 本地领先 `origin/main` 34 个提交；`git status` 中 `desktop/`、`crates/core/` 的修改是 03B 既有工作，不是本轮 OPS-02 写入。
- 本轮只新增/修改：`AGENTS.md`、`tools/safe-python/**`、`docs/DP-DEV-OPS-02*`、`docs/screenshots/dev-ops-02/**`。

---

## A. 统一启动器架构和调用方法

### A.1 组成

| 层 | 路径 | 作用 |
|---|---|---|
| PowerShell 入口 | `tools/safe-python/Invoke-SafePython.ps1` | profile、预检、预算、互斥、监控、日志、退出码 |
| Windows 原生 helper | `tools/safe-python/SafePythonLauncher.cs` | Job Object、`CreateProcessW`、Assign、Resume、Query |
| 验证脚本 | `tools/safe-python/tests/run-tests.ps1` | 12 项统一测试，生成 `test-summary.txt` / `test-results.json` |

没有安装全局 Python hook，没有替换 `python.exe` / `python3`；入口只对显式调用它的任务生效。

### A.2 调用方法

```powershell
pwsh -NoProfile -File tools\safe-python\Invoke-SafePython.ps1 `
  -Profile medium `
  -LogPath "$env:TEMP\my-task.jsonl" `
  -PythonArgs @('tools\my_script.py', '--arg', 'value')
```

常用参数：

- `-Profile small | medium | large`
  - `small = 512 MiB`
  - `medium = min(1 GiB, physical_RAM × 10%)`
  - `large = min(2 GiB, physical_RAM × 20%)`
- `-LimitMiB`：只能调低，超过 profile cap 直接拒绝。
- `-TimeoutSeconds`：默认 `3600`。
- `-MetricsIntervalMs`：默认 `250`。
- `-PreflightOnly`：只做资源预检，不启动 Python。
- `-DryRun`：只打印解析结果，不启动 Python。
- `-LogPath`：JSONL 日志路径；默认 `%LOCALAPPDATA%\DeepPrediction\safe-python\logs`。
- `-TestFault preflight-fail | assign-fail`：仅测试注入，正式任务禁用。
- `-HoldBeforeResumeMs`：仅用于 `CREATE_SUSPENDED` 取证。

退出码：`0` 正常；`2` 预检拒绝；`3` 启动 / Assign / Resume 失败；`4` medium/large 互斥占用；`85` 85% 软上限停止；`124` 超时；其他为 Python 退出码。

### A.3 监控字段

JSONL 日志包含 profile、Python 路径、参数、工作目录、预检字段、Job limit、系统可用内存、System Commit 百分比、PID / `process_ids`、`total_processes`、`job_commit_bytes`、`job_peak_bytes`、`PeakJobMemoryUsed`、`PeakProcessMemoryUsed`、70% WARN、85% STOP、final。

---

## B. Job Object 限制和进程创建时序

### B.1 创建顺序

C# helper 的顺序是固定的：

1. `CreateJobObject`
2. `SetInformationJobObject`，flags `0x100 | 0x200 | 0x2000`
   - `JOB_OBJECT_LIMIT_PROCESS_MEMORY`
   - `JOB_OBJECT_LIMIT_JOB_MEMORY`
   - `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`
3. `CreateProcessW`，flags `CREATE_SUSPENDED (0x4) | CREATE_UNICODE_ENVIRONMENT (0x400)`
4. `AssignProcessToJobObject`
5. 确认 Assign 成功后才 `ResumeThread`
6. Assign 失败：`TerminateProcess` 被挂起的子进程，关闭 Job / 进程 / 线程句柄，PowerShell 以 `3` 失败
7. 未使用 `CREATE_BREAKAWAY_FROM_JOB`

Python 创建的子进程默认继承同一 Job；`KILL_ON_JOB_CLOSE` 保证入口异常退出时清理本任务的进程树。

### B.2 查询口径

- `QueryInformationJobObject` class `1`：`ActiveProcesses`、`TotalProcesses`、`TotalTerminatedProcesses`
- class `9`：`JobMemoryLimit`、`ProcessMemoryLimit`、`PeakJobMemoryUsed`、`PeakProcessMemoryUsed`
- class `3`：动态 PID 列表
- `JobCommitBytes`：对 Job 内每个 PID `OpenProcess` + `GetProcessMemoryInfo`，累加 `PrivateUsage`
- `GlobalMemoryStatusEx`：总/可用物理内存
- `GetPerformanceInfo`：System Commit 总量、上限、PageSize

`PeakJobMemoryUsed` 是 Job 的高水位统计，可能高于 `JobMemoryLimit`；当前 Commit 以 `job_commit_bytes` 和实际分配失败为准。

---

## C. 资源预检与实际预算

### C.1 预检门槛

- 可用物理内存 ≥ `max(2 GiB, total RAM × 20%)`。
- System Commit 使用率 `< 75%`。
- 同一时间最多一个 medium / large Job：命名 Mutex `Local\DeepPrediction.SafePython.Heavy`；第二个直接 `4`，不等待。

### C.2 本机实测

`-PreflightOnly` 实测：

- Total physical：`42,326,388,736 B`（39.42 GiB）
- Available physical：`21,322,051,584 B`（19.86 GiB）
- System Commit：`28,461,051,904 / 49,842,581,504 B`（57.1%）
- 最低可用门槛：`8,465,277,747 B`（7.88 GiB）
- 结果：`ok=true`，exit `0`

后续测试中 Commit 约 `58%`，可用物理内存约 `20.8 GB`，预检均为 `ok=true`。

### C.3 默认预算

| Profile | 用途 | 默认 Job 限制 |
|---|---|---|
| small | 简短诊断、文本解析 | 512 MiB |
| medium | 单窗口 / 小批量数据 | `min(1 GiB, RAM × 10%)` |
| large | Parquet、图片批量 | `min(2 GiB, RAM × 20%)` |

`-LimitMiB` 只能降低；不得自行提高。达到 70% WARN，85% 停止当前 Job，100% 由 Job Object 硬 Commit 限制阻止。

---

## D. 12 项测试结果

统一 runner：`tools/safe-python/tests/run-tests.ps1`；证据目录 `docs/screenshots/dev-ops-02/tests`；`test-summary.txt` 与 `test-results.json` 均由 runner 生成。

| # | 测试 | 结果 | 关键观测 |
|---|---|---|---|
| 1 | 普通 small 任务 | PASS | exit 0；`SMALL_OK`；final `active_processes=0` |
| 2 | 128 MiB 单次分配 | PASS | exit 1；`MEMORY_ERROR`；final active 0 |
| 3 | 140 MiB 超限申请 | PASS | exit 1；`MEMORY_ERROR`；final active 0 |
| 4 | 子进程继承 Job | PASS | `max_total_processes=4`；`max_active=4`；final active 0 |
| 5 | 多子进程总 Commit 受限 | PASS | exit 85；`max_total_processes=4`；`peak_job_mib=132.43`；final active 0 |
| 6 | CREATE_SUSPENDED 时序 | PASS | `suspended_event=True`；sentinel before `False` → after `True`；workers before 1 → after 0 |
| 7 | Assign 失败 fail-closed | PASS | exit 3；`start_failed=True`；sentinel `False`；workers 0 |
| 8 | 85% 软上限停止 | PASS | exit 85；`stop_event=True`；`stop_sample=True`；`peak_job_mib=110.81`；final active 0 |
| 9 | medium/large 互斥 | PASS | first started；second exit 4；`heavy_busy`；workers before 1 → after 0 |
| 10 | 用户 Python 隔离 | PASS | user before/after `True`；job exit 0；job final active 0 |
| 11 | 不安全预检拒绝 | PASS | exit 2；`SAFE_PY_PREFLIGHT_REJECTED`；sentinel `False`；workers 0 |
| 12 | Parquet 分批读取 | PASS | 10 row groups；50,000 rows；7 batches；`max_batch_rows=8192`；final active 0 |

**12 / 12 PASS。**

补充说明：

- 第 5 项本次在 250 ms 采样下先触发 85% 停止（当前 `job_commit_bytes=123,588,608`，92.08%），所以退出码是 `85` 而不是 `1`；`PeakJobMemoryUsed=138,858,496`（132.43 MiB）高于 128 MiB 上限，但这是 high-water 统计值，当前 Commit 未超过 128 MiB。硬限制由第 2、3 项直接证明。
- 第 7 项的 `assign-fail` 是通过注入无效 Job 句柄实际走失败分支，不是自然故障；sentinel 未写入、进程被终止、退出码 3。
- 第 11 项的 `preflight-fail` 是注入“Commit 80%”触发拒绝；正常预检在每次 start 日志中为 `ok=true`。
- 第 12 项使用 50,000 行、310,092 B 的小 Parquet fixture，未使用真实 3 GB 数据。

证据：

- `docs/screenshots/dev-ops-02/tests/test-summary.txt`（2,580 B；31 行；SHA256 `02DED9C7BF3C3446AC1090099B4548DD3B34ADF8AF9A8DA7611AD7C116549F21`）
- `docs/screenshots/dev-ops-02/tests/test-results.json`（3,852 B；96 行；SHA256 `78EF7CA8C8C94FC05E087F912DEC9E35BB4AA90FDCE50B47883503FCE1875143`）
- 每个测试的 `.jsonl` 日志与 `.out` / `.err` 在同目录。

---

## E. 对现有 Python 启动路径的接入清单

| 路径 | 性质 | 本轮状态 |
|---|---|---|
| `tools\safe-python\Invoke-SafePython.ps1` | 新统一入口 | **已接入**；所有 12 项测试经此运行 |
| `tools\safe-python\SafePythonLauncher.cs` | 新 Job helper | **已接入**；通过 `Add-Type` 加载 |
| `tools\safe-python\tests\*.py` | 测试 worker | **已接入**；仅测试 runner 使用 |
| `deploy\inspect-live-ledger.py` | 生产 VPS 只读 SQLite 诊断 | 未接入；服务器路径，不是本地 Agent 数据处理；本轮未操作 VPS |
| `%TEMP%\make_03a_patch.py` | 仓库根下历史异常目录 | 未接入；不是正式工具；本轮未修改 |
| 03B 会话内联 `python -c` + 全量 `pq.read_table` | 历史候选命令 | 未接入；没有持久脚本；不得再直接运行 |
| `html/scripts/shot.py` | 内置 Skill，`python3` | 未接入；在系统 Skill 目录，不在仓库；未全局劫持 |
| `pdf/scripts/*` | 内置 Skill，`python` / `python3` | 未接入；同上 |
| `ppt/scripts/*` | 内置 Skill，`python3` | 未接入；同上 |
| `jimeng-drama/scripts/breakdown/project.py` | 内置 Skill，`python3` | 未接入；同上 |
| `C:\Users\<user>\scoop\apps\python\current\py.exe` | 用户自己的 Python 启动器 | 不管理；不得杀用户进程 |
| `docs` 中的历史 Python 命令 | 文档记录 | 不是当前执行路径 |

Rust workspace 本身没有运行时 Python 调用路径；以上是本地 Agent / Skill / 部署脚本的实际入口。

---

## F. 未接入路径及原因

- **内置 Skill 的 Python 脚本**：`html`、`pdf`、`ppt`、`jimeng-drama` 的脚本在系统 Skill 目录下，不在仓库；本轮没有安装全局 `python` hook，也没有修改 Skill。调用其中 medium / large 任务前，必须显式用 `Invoke-SafePython.ps1` 包裹；否则报告为“未接入 / 未保护”。
- **`deploy\inspect-live-ledger.py`**：服务器只读账本诊断，路径指向 `/var/lib/deep-prediction-live/live.sqlite`；本轮禁止操作生产 VPS，故不接入。
- **`%TEMP%\make_03a_patch.py`**：仓库根下的历史临时/异常目录，不是正式工具；未修改、未接入。
- **03B 内联 `python -c` 全量 `read_table`**：没有持久脚本文件，无法“接入”；只能通过规则禁止再次直接运行，并要求使用安全入口 + Parquet batch。
- **用户自己的 Python**：`py.exe`、用户手动启动的 Python 不属于 Agent 管理范围；安全入口不会碰它们。
- **`Job Memory Limit Notifications`**：本轮未实现；当前是 250 ms 轮询 + 85% 主动 `Terminate` + 100% 硬限制。不是 Completion Port 通知方案。
- **`python.exe` 全局 shim**：未安装；会改变用户环境且超出本轮“最小实现”范围。

---

## G. Git diff 与 AGENTS.md SHA256

- `AGENTS.md`：62,692 B / 905 行；SHA256 `8DF8D163E57336B523C9BF70571A033C8854799F658B87BAD36CE7D7BA280A7A`。
  - OPS-01 后基线：58,497 B / 853 行；OPS-02 新增 52 行 / 4,195 B。
- 新增未跟踪：`tools/safe-python/SafePythonLauncher.cs`、`tools/safe-python/Invoke-SafePython.ps1`、`tools/safe-python/tests/*.py`、`tools/safe-python/tests/run-tests.ps1`。
- 新文件哈希：
  - `SafePythonLauncher.cs`：23,099 B / 621 行 / `1955727EF21EC33B35CC4E93EE33275FDB6D708C34F60B2D5B8A8B56D06CB75D`
  - `Invoke-SafePython.ps1`：13,289 B / 378 行 / `A3AE4FBAF915F98AFD2D0ACF6A2697BF284E1CD555A0C35F4FBAFA6879278F36`
  - `run-tests.ps1`：20,016 B / 353 行 / `EFF7104A633F6063A1B68F59E6C1B473C6FBBB811AD3298A7C3E45D47CE73577`
- `git status -sb`：`## main...origin/main [ahead 34]`；`AGENTS.md` 修改；`tools/` 未跟踪；`desktop/`、`crates/core/` 是 03B 既有修改。
- `git diff --numstat -- AGENTS.md` 为 `397 0`（相对 HEAD 只有新增，无删除；其中 OPS-01 为既有新增，OPS-02 为 52 行）。
- 未 `git add -A`、未提交、未推送。

---

## H. 生产 Shadow 隔离证明

- 受保护文件哈希与 OPS-01 基线完全一致：
  - `crates/core/src/shadow.rs` `8BD72CF3EA00076915E997F2E869209047FA2B13E9E5E4854B76DDEF73C098BC`
  - `crates/core/src/ws.rs` `15A812712B1BFC4506258052FBFC37B84B76ECC910904E4D42A5CAB3B8011FC7`
  - `crates/core/src/recording_api.rs` `49D0082E62FE89392C6319FDEE24104D7B944ECB91F32039C036A170E3CA8345`
- `git status --porcelain -- .gate-ref .gate-book .gate-labels` 为空；Gate fixtures 未改。
- 本轮未执行 SSH / VPS 命令；未停止或重启 `dp-shadow`；未启动 `dp-live`；未接触 Kill Switch；未进行真实交易。
- 未修改 GPUI 页面；`desktop/` 的未提交变更属于 03B，不是 OPS-02 写入。
- 测试结束后按命令行过滤 `worker_sentinel.py` / `worker_alloc.py` / `worker_children.py` / `worker_sleep.py` / `user_process.py`，残留为 0；未使用 `Stop-Process -Name python`。
- **结论：DP-DESKTOP-03B 与生产 Shadow 不受 OPS-02 影响。**

---

## I. 上次 39.49 GiB Python 资源事件与新防护措施的对应关系

### I.1 CONFIRMED

OPS-01 已取得 Event ID 2004：

- 本地时间 `2026-12-12 23:34:48.519`
- `SystemCommitLimit = 71.45 GiB`
- `SystemCommitCharge = 71.44 GiB`
- `PhysicalMemorySize = 39.42 GiB`
- `PhysicalMemoryUsage = 39.34 GiB`
- 进程：`python.exe`，PID `30896`，CreationTime `2026-12-12 23:34:12`，`CommitCharge = 39.49 GiB`，Version `3.13.16150.1013`
- 23:50:01 异常关闭；23:50:47 重启。

即：事件和进程证据成立；**39.49 GiB 是 Python 进程的 CommitCharge，不是物理 RAM 总量**。

### I.2 LIKELY

03B 会话中的内联 `python -c` 全量 `pq.read_table` 读取 316 个 Parquet、669,731,092 行，是候选命令；与该事件的因果仍为 `LIKELY`，不是 `CONFIRMED`。

### I.3 UNVERIFIED

- 历史 PID `30896` 的准确 CommandLine 未取得（Security 4688 未记录，Prefetch 无 Python 记录）。
- Parent PID / Peak Working Set / 操作者动作未取得。
- 没有历史进程采样曲线，无法做更细的归因。
- 没有 2004 也不能直接断言没有 RAM 压力；本次有 2004，但具体命令仍不能冒充已证实。

证据：`docs/screenshots/dev-ops-01/event-2004.xml`、`event-log-investigation.txt`、`docs/DP-DEV-OPS-01-REPORT.md`。

### I.4 与新防护的映射

- `large` profile 上限 `min(2 GiB, 42,326,388,736 × 20%) = 2 GiB`。
- 85% 约 `1.7 GiB` 即停止；100% 由 Job Object 硬限制阻止。
- 当前事件如果由新入口启动，预检和 2 GiB 硬限制会在达到 39.49 GiB 前阻断；但这是**预防性映射**，不能追溯证明旧事件一定由该命令产生。
- 03B 的内联命令没有自动被新入口接管；必须改为显式安全入口 + Parquet row group / batch。
- 第 2、3 项测试证明 128 MiB 硬限制对 128 / 140 MiB 申请生效；第 5 项证明多子进程总 Commit 受 Job 控制。没有用真实 3 GB 数据测试 OOM。

---

## 附录 A. AGENTS.md 新章节与原规则保留

### A.1 位置与哈希

- 新章节：`AGENTS.md` 661–712 行，标题 `## 统一 Python 安全启动入口（DP-DEV-OPS-02）`。
- 原文副本：`docs/DP-DEV-OPS-02-agents-section.md`，52 行，4,247 B，SHA256 `23EBEB4E2B59EF6479E417ABF414E9F7378136FE6AC5613A4611DC016F63B458`。
- `AGENTS.md` 整体：62,692 B / 905 行；SHA256 `8DF8D163E57336B523C9BF70571A033C8854799F658B87BAD36CE7D7BA280A7A`。

### A.2 原规则保留

- `## Windows 后台 GUI 调试与桌面隔离规范` 仍在 543 行。
- `## Python 与本机资源安全规范` 仍在 585 行。
- `## 外部主控协作与附件交付规范` 从 661 行后移到 713 行，仅是插入新章节造成的位移。
- `git diff --numstat -- AGENTS.md` 为 `397 0`：相对 HEAD 只有新增，无删除；OPS-02 只贡献 52 行。

### A.3 新章节内容摘要

- Agent 默认使用 `tools\safe-python\Invoke-SafePython.ps1`；medium / large 必须硬限制。
- `small / medium / large` 默认预算；`-LimitMiB` 只能降低。
- `CREATE_SUSPENDED` → Assign → Resume；Assign 失败必须 `3` 失败关闭，不得无保护继续。
- 预检 `< 75%` Commit、可用内存门槛、同一时间一个 heavy Job。
- 70% WARN、85% STOP、100% 硬限制；`PeakJobMemoryUsed` 是 high-water。
- 退出码 `0/2/3/4/85/124`；日志默认目录与 JSONL 字段。
- 内置 Skill 的直接 Python 调用仍属未接入路径；medium/large 必须包裹或报告未保护。
- 用户自己的 Python 不受管理；不得 `Stop-Process -Name python`。
- 3 GB 级 Parquet 必须 row group / batch / projection / 流式落盘；禁止全量 `read_table` / `read_parquet`。
- 本入口不修改账户、安全策略、Kill Switch、生产 Shadow 或交易配置。

---

## 附录 B. Windows 虚拟桌面、UIA、WGC 与豆包虚拟桌面

本轮按主控裁决**不进行非活动虚拟桌面专项实验**；以下结论来自 OPS-01，状态未改变。

### B.1 官方只读接口

使用官方 `IVirtualDesktopManager`（CLSID `AA509086-5CA9-4C25-8F95-589D3C07B48A`，IID `A5CD92FF-29BE-454C-8D04-D82879FB3F1B`）只读查询：

- 顶层窗口 225；`IsWindowOnCurrentVirtualDesktop = True` 225，`False` 0。
- 可见窗口 24；桌面 ID 可读。
- 当前机器没有非活动桌面测试窗口；本轮没有 `Win+Ctrl+D` / `Win+Tab` 切换。
- 因此 **非活动桌面 UIA = UNVERIFIED；非活动桌面 WGC = UNVERIFIED**；这不是“不可用”的证明，而是缺少安全测试窗口。

### B.2 非前台 UIA

OPS-01 在同一活动桌面、目标 GPUI 窗口非前台时：

- 读取 40 个控件，根节点 `deep-prediction · 只读监控`。
- UIA Invoke `下一窗 ›` 成功，控件数 41，截图显示 `#1509/2965 → #1510/2965`。
- UIA Invoke `‹ 上一窗` 成功，恢复到 `#1509/2965`。
- Invoke 前后前台始终是用户的 `梦幻西游：时空`；未调用 `SetForegroundWindow`、`SetFocus`、`SendInput`。

结论：**同一活动桌面内的非前台 UIA 读取与 Invoke 可用，且不抢前台**；不能替代非活动虚拟桌面结论。

证据：`docs/screenshots/dev-ops-01/uia-background.txt`、`uia-after-next.txt`、`uia-after-restore.txt`、`uia-background-check.txt`。

### B.3 WGC 后台窗口截图

OPS-01 的 WGC helper 直接按窗口标题 `只读监控` 捕获，没有激活窗口；当时前台是 `MyLive`：

- helper 退出码 `0`。
- 截图：`docs/screenshots/dev-ops-01/wgc-background-gpui.png`，SHA256 `3EAD4A65D2A628EDB8800D0A36C181BF26C32406013FD72321635D68B868A9A5`。
- 捕获前后前台都是 `MyLive`，GPUI 从未变成前台。
- 截图显示真实 GPUI 渲染，不是黑屏或 flatten。

结论：**WGC 指定窗口捕获在当前活动桌面上可绕过前台遮挡，不抢焦点**。`PrintWindow` 未在本轮重试；03B 已确认 GDI/PrintWindow 对该 GPUI 窗口输出纯黑。非活动桌面 WGC 仍为 `UNVERIFIED`。

### B.4 豆包虚拟桌面

结论：本会话 **UNAVAILABLE / UNVERIFIED**。

- 本会话可用环境只有 `client:1044603:2002628908723776`（Windows）和 `vm`（Linux），没有返回豆包虚拟桌面执行环境。
- 用户此前从“本地电脑 → 操作电脑 → 豆包虚拟桌面”尝试，授权失败；错误码和详细原因未记录。
- 本轮没有重试授权、没有读取/导出凭据、没有修改 Windows 密码/账户类型/安全策略、没有把项目/数据集/真实配置/交易密钥上传到云电脑。

因此豆包虚拟桌面不能作为默认后台调试路径；当前回退是 Windows Virtual Desktop（若用户批准创建/切换）+ 同活动桌面非前台 UIA + WGC。证据：`docs/screenshots/dev-ops-01/doubao-virtual-desktop-check.txt`。

---

## 附录 C. 未覆盖 / 未验证

1. 非活动虚拟桌面的 UIA / WGC 仍为 `UNVERIFIED`；按主控裁决本轮不做专项实验。
2. 豆包虚拟桌面授权失败原因未记录；本会话无可用授权环境。
3. Job Memory Limit Notifications 未实现；当前只有轮询、85% 停止和硬限制。
4. `PeakJobMemoryUsed > JobMemoryLimit` 是 high-water 统计差异，不是当前 Commit 超过硬限制；已在报告中单列。
5. 内置 Skill 的 Python 脚本仍未接入统一入口；需要后续单独决策，不能声称已保护。
6. `assign-fail` / `preflight-fail` 是测试注入；真实环境下的自然失败仍需观测。
7. 没有对 3 GB 归档做全量 OOM 测试；只做了 50,000 行 Parquet 分批验证。

---

## 结论

统一安全入口、Job Object 硬限制、`CREATE_SUSPENDED` 时序、子进程继承、85% 提前停止、用户 Python 隔离、预检拒绝和 Parquet 分批读取均已有实际运行证据；12 / 12 通过。AGENTS 只新增 OPS-02 章节，未删除原有规则；生产 Shadow、Core、策略、Kill Switch 和 Gate fixtures 未受影响。等待主控验收，不自行开始 Replay / Shadow 重构。
