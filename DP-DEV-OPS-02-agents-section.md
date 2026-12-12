## 统一 Python 安全启动入口（DP-DEV-OPS-02）

**适用范围：**所有 Agent 启动的 Python、图片处理、数据分析和自动化脚本，尤其是 medium / large 任务。本入口是 Agent 的默认 Python 启动方式；内置 Skill 内部的直接 `python` 调用属于未接入路径，不等同于已受保护。

### 默认入口

- PowerShell 入口：`tools\safe-python\Invoke-SafePython.ps1`。
- Windows 原生 helper：`tools\safe-python\SafePythonLauncher.cs`，通过 `Add-Type` 加载；不安装全局 Python hook，不劫持 `python.exe` / `python3`。
- 调用示例：

```powershell
pwsh -NoProfile -File tools\safe-python\Invoke-SafePython.ps1 `
  -Profile medium `
  -LogPath "$env:TEMP\my-task.jsonl" `
  -PythonArgs @('tools\my_script.py', '--arg', 'value')
```

- `-Profile small | medium | large`。默认 Job 上限：`small=512 MiB`；`medium=min(1 GiB, physical_RAM × 10%)`；`large=min(2 GiB, physical_RAM × 20%)`。
- `-LimitMiB` 只能把预算调低；超过 profile 上限会被拒绝。不得自行提高预算。
- `-PreflightOnly` 只做资源预检；`-DryRun` 只打印解析结果。
- `-TestFault` 仅用于验收测试注入；正式任务不得使用 `preflight-fail` / `assign-fail`。

### 进程创建与失败关闭

- 顺序固定为：`CreateJobObject` → 设置 `JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_JOB_MEMORY | JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` → `CreateProcessW`（`CREATE_SUSPENDED`）→ `AssignProcessToJobObject` → `ResumeThread`。
- `AssignProcessToJobObject` 失败时必须终止被挂起的子进程、关闭 Job/进程/线程句柄，并以退出码 `3` 失败；不得在未受 Job 保护的情况下继续启动大型任务。
- 不得使用 `CREATE_BREAKAWAY_FROM_JOB` 绕过父 Job。
- Python 创建的子进程继承该 Job；任务结束或失败关闭 Job 时，只能清理本任务创建的进程树。

### 资源预检与预算

- 启动 medium / large 前：可用物理内存至少 `max(2 GiB, total RAM × 20%)`；System Commit 使用率必须 `< 75%`。
- 同一时间最多一个 medium / large 安全 Job；第二个直接以退出码 `4` 拒绝，不等待。
- 默认超时 `-TimeoutSeconds 3600`；默认采样间隔 `250 ms`。
- 达到 Job 预算 70%：WARN；达到 85%：停止当前 Job（退出码 `85`）；达到 100%：由 Job Object 硬 Commit 限制阻止进一步申请。
- `PeakJobMemoryUsed` 是 Job 的高水位统计值，可能高于 `JobMemoryLimit`，不能把它当作当前 Commit；硬限制以 `Job commit` 和分配失败为准。

### 日志与退出码

- 默认日志目录：`%LOCALAPPDATA%\DeepPrediction\safe-python\logs`；可用 `-LogPath` 指定。
- JSONL 记录包含：profile、Python 路径、参数、工作目录、预检字段、Job limit、系统可用内存、System Commit 百分比、worker PID、`process_ids`、`JobProcessCount`、`job_commit_bytes`、`PeakJobMemoryUsed`、`PeakProcessMemoryUsed`、70% WARN、85% STOP、final。
- 退出码：`0` 正常；`2` 预检拒绝；`3` 启动 / Assign / Resume 失败；`4` medium/large 互斥占用；`85` 85% 软上限停止；`124` 超时；其他为 Python 退出码。
- 不得把退出码 `3` / `2` 当作成功，也不得在失败后无保护重试。

### 使用边界

- Agent 启动 medium / large Python 时必须使用本入口；small 任务也应优先使用。不得直接用 `python.exe` 绕过。
- 用户自己的 Python 程序不受本入口管理；不得为了“统一”而终止用户的 Python 进程。
- 内置 Skill 的 `html/scripts/shot.py`、`pdf/scripts`、`ppt/scripts`、`jimeng-drama/scripts/breakdown/project.py` 等目前仍直接调用 Python；调用其中 medium / large 任务前，必须用本入口包裹，或报告为未接入 / 未保护。
- 3 GB 级 Parquet 归档必须使用 `pyarrow.parquet.ParquetFile`、row group、record batch、列投影、分区 / 时间过滤和边处理边落盘；禁止无理由全量 `read_table` / `read_parquet` 或把全部结果先放进列表。
- 本入口不修改 Windows 账户、安全策略、Kill Switch、生产 Shadow 或交易配置；不得用于生产 VPS 上的 Python 任务。

