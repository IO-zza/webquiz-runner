# webquiz-runner 重写计划：100 倍、删一半、bug 变属性、测试、不变量

> 目标：**功能不减少**（README 的能力清单逐条落地），同时达成
> ① 引擎切片快 100 倍　② 代码库砍掉一半　③ 每个修过的 bug 变成一个属性
> ④ 有能离线跑的测试体系　⑤ 隐式不变量要么给出证明，要么给出反例。
>
> 本文件是**决策与验收文档**，不是教程。所有数字标了来源：`实测` = 本机刚跑出来的，
> `推算` = 从代码常量推出来的，`待测` = P0 用 `scripts/bench.ps1` 采集。

---

## 0. 结论先行

| 要求 | 能不能做到 | 关键结论 |
|---|---|---|
| 快 100 倍 | **分切片看**：可以 | 「每题我们自己花的时间」从 3.5s 降到 ~30ms（×117，其中 356ms 进程启动 + 331ms `Add-Type` 是**实测**白送的）；整卷端到端 240s → ~17s（×14）；考试页受物理点击限制 40s → ~2.5s（×16）。**端到端 100 倍必须换算法（批处理提问 + 本地并行推理），单纯优化代码到不了。** |
| 删一半代码 | 可以 | 生产代码 2059 → ≤1030 行（−50%）；整仓（含 `tools/` 遗产 3311 行）5370 → ~1050（−80%）。前提是先有离线测试，否则「删一半不弄坏」无法判定。 |
| bug 变属性 | 可以，且可机器强制 | 已从 git/文档/录制数据里考古出 16 个历史缺陷 → 16 条属性；`tests/regressions/registry.psd1` 做覆盖率门禁：注册表里任一条没有对应测试，`verify.ps1` 直接失败。 |
| 测试 | 可以，零新依赖 | 5 层：静态属性 / 纯函数单测 / 属性测试（自写生成器+收缩）/ 录制回放（用 `runs/shots/uia_all.json` 的 324 个节点）/ 真实浏览器冒烟。全离线、无浏览器可跑 L0–L3。 |
| 不变量 | 5 条可证、3 条已找到反例 | 用穷举模型检查（状态空间 ≤10⁴，Python 3.11 已具备）代替 TLA+／Z3，把「证明」做成可重跑脚本。**读代码 + 跑录制数据时就已抓到 5 个现存缺陷**（见 §7.3），这就是这套方法的第一次结账。 |

**一句话**：这不是「优化一下」，是把「脚本」改成「纯函数核心 + 两个瘦适配器」，然后让
「删掉一半」「每个 bug 一条属性」「不变量机器验证」三件事互相买单——删掉的是重复和死码，
删出来的空间放测试，测试把删坏的东西当场拦住。

---

## 1. 现状基线（有据可查）

### 1.1 规模

| 区域 | 文件数 | 行数 | 说明 |
|---|---|---|---|
| `src/*.ps1` + `src/panel.html` | 6 | 1901 | 生产代码主体 |
| `dsh-plugin/` | 4 | 158 | 控制条 + 插件壳 |
| **生产合计** | 10 | **2059** | 「删一半」的分母（`git ls-files` 口径） |
| `../tools/`（旧实验场，未纳入 git） | 30 | **3311** | 迭代考古层：`exam_click`→`exam_click2`→`exam_fill`→`exam_solid`→`exam_verify`→`exam_verify2` 等 |
| `runs/`（录制产物） | 338 个文件 | — | 回放夹具金矿：`shots/uia_all.json` = 324 节点完整无障碍树 |

### 1.2 时序账单（`推算`，P0 用 `bench.ps1` 换成实测）

单题（作业页，`-Review on`）我们自己花掉的时间：

| 环节 | 位置 | 耗时 | 本质 |
|---|---|---|---|
| 进程启动 | `batch.ps1:133` 每题 `Start-Process pwsh` | **356ms 实测** | 每题目的一次性税 |
| `Add-Type` 内联 C# 编译 | `quiz.ps1:51-95`、`unified.ps1:33-47` | **331ms 实测** | 同上 |
| 取卷 `Ctrl+A/Ctrl+C` | `quiz.ps1:222-232` | 180+120+120+350 ≈ **770ms** | 用剪贴板搬一份全文 |
| 提问轮询 | `quiz.ps1:298-304` | 300ms 粒度 × 稳定 2 次 + 每轮 `Get-Doc` 全树 `GetText` | 轮询代替事件 |
| 落选项 | `quiz.ps1:357-380` | 每字母 320ms + 250ms + 两次全树 `FindAll` | 固定睡眠 |
| 二次取样 | `quiz.ps1:560` | 上述提问链路再来一遍 | — |
| **合计（不含外部助手 6–11s）** | | **≈ 3.5–6s/题** | |

对照 README 自述：20 题整卷 **40s**（2s/题，考试页，纯点击）；作业页 27 题 ≈ 3.6min。

**纯函数成本参照**：把 `Parse-Paper` 单独拿出来打 200 次，30 题的卷子 **0.80ms/次**（`实测`）。
也就是说「解析 → 判定 → 计划」这一层本来就是亚毫秒，今天 3.5s 里 99.98% 是 I/O 仪式
（启动进程、编译 C#、睡眠、搬运剪贴板、全树遍历）。**这就是 100 倍的来源：不是让计算更快，
是不再为每道题付一次仪式费。**

### 1.3 重复与死码清单（删除的弹药，逐条有位置）

| # | 事实 | 证据 |
|---|---|---|
| D1 | `tools/hud.ps1` 与 `src/hud.ps1` **字节相同**（SHA256 前 12 位 `D96A1AD4BF2F`） | 实测文件哈希 |
| D2 | `tools/xhs.ps1`(584) 与 `src/quiz.ps1`(611) 是同一份代码的两个分叉 | 实测行数/哈希 |
| D3 | `tools/panel.html`(232) 与 `src/panel.html`(391) 分叉 | 实测 |
| D4 | 三套 P/Invoke 点击实现：`quiz.ps1:54 Kb.ClickAt`、`unified.ps1:37 W32.Click`、`tools/exam_click2.ps1` | 读代码 |
| D5 | 两套窗口发现：`quiz.ps1:103 Get-BrowserWindow`、`unified.ps1:52 Get-Browser` | 读代码 |
| D6 | `batch.ps1:22 -Resume` 声明后从未读取 | `Select-String '\$Resume'` 只命中 1 行 |
| D7 | `unified.ps1:121 $args2` 赋值后从未使用 | 同上 |
| D8 | `unified.ps1:123` 调用 **不存在的** `runner.ps1` | `src/` 只有 `batch.ps1` |
| D9 | `panel.ps1:126 function Start-Job` **遮蔽内置 cmdlet** | 读代码 |
| D10 | `quiz.ps1:395 Get-PaperSafe` 的重试逻辑与 `Select-TargetTab` 自动探测重复 | 读代码 |
| D11 | `Get-PaperCached` 与 `Read-PaperCacheFile` 各自 `ConvertFrom-Json` 一次缓存文件 | `quiz.ps1:406-424` / `430-436` |
| D12 | 三个采样窗口变体（12×12@X+3、18×18@X+44、36×30@X+38）散落在历史脚本里 | `tools/exam_verify.ps1` / `exam_click2.ps1` / `unified.ps1:158` |
| D13 | 每题的 `Write-Host` 报告模板在 `quiz.ps1:596-608`、`batch.ps1:186`、`unified.ps1:250-273` 各写一遍 | 读代码 |

---

## 2. 目标架构：纯函数核心 + 端口 + 两个适配器

原则：**所有「会失败、会阻塞、会变」的东西都在边界上，核心只做确定性的变换。**
PowerShell 里不搞接口类，用「注入的脚本块/对象」当端口，测试传假货即可。

```
src/
  engine/                 # 纯函数，零 UIA / 零 GDI / 零 Start-Process / 零 sleep
    Paper.psm1            #   Parse-Paper（多格式）、Get-PaperFingerprint、Normalize-OptionText
    Answer.psm1           #   Parse-AnswerLetters、Resolve-Answer（三策略 + 律）
    Plan.psm1             #   New-SelectionPlan（当前态 + 目标 → 点击计划）、Test-PlanDone
    Probe.psm1            #   Get-MarkerRect（几何）、Test-MarkerHit（像素统计 → 布尔）、Get-Calibration
    Ledger.psm1           #   New-LedgerRow、Add-LedgerRow、Read-Ledger、Resume-Plan、ConvertTo-Markdown
    Status.psm1           #   Save-Status、Read-Status、Get-Progress
  io/                     # 适配器：唯一允许碰 UIA / Win32 / 磁盘的地方
    Uia.psm1              #   窗口/文档/标签/题组/选项发现 + 元素表缓存 + 顶层单实例 P/Invoke
    Input.psm1            #   批量 SendInput（一次数组发完）、按键、组合键
    Screen.psm1           #   一次截图 + 多次采样（不再每选项截一次屏）
    Assistant.psm1        #   侧边栏提问：事件驱动等待 + TextPattern 局部读取 + 整卷批问
    Panel.psm1            #   极简 HTTP 路由（回环 + token + 无通配 CORS）
  quiz.ps1                # CLI：55 行
  batch.ps1               # CLI：75 行
  exam.ps1                # CLI：65 行（合并 unified.ps1）
  panel.ps1               # CLI：35 行
  hud.ps1                 # CLI：85 行
  panel.html / client.js  # 200 / 120 行
tests/
  fixtures/uia/*.json     # 从 runs/shots 冻结：324 节点整树 + 3 种页型
  fixtures/paper/*.txt    # 作业页 / 考试页 / 带 "(单选题, 2 分)" 的真实格式
  L0-static.ps1  L1-unit.ps1  L2-props.ps1  L3-replay.ps1  L4-diff.ps1  L5-smoke.ps1
  regressions/registry.psd1   # BUG-ID → 属性 → 测试文件（覆盖率门禁）
scripts/
  verify.ps1   # 一条命令跑 L0–L4，目标 <10s
  bench.ps1    # 引擎切片吞吐 + 端到端计时
  record.ps1   # 把当前页面的 UIA 树 dump 成夹具
```

### 2.1 能力矩阵（「功能不减少」的验收合同）

README 里每一条能力都要能在新架构里指到归属，缺一条就不许合并：

| ID | 能力 | 现状 | 重写后归属 | 验收 |
|---|---|---|---|---|
| C1 | `doctor` 自检（窗口/文档/题组/输入框/选项数） | `quiz.ps1:476` | `quiz.ps1` + `Uia.psm1` | L3 回放输出一致 |
| C2 | `sidebar` 自动点开侧边栏 | `quiz.ps1:460` | `quiz.ps1` + `Input.psm1` | L5 |
| C3 | `paper [ -Json -Refresh -Out ]` + 缓存指纹 | `quiz.ps1:487` | `Paper.psm1` + `Uia.psm1` | L1 + L4 |
| C4 | `state [ -Json ]` | `quiz.ps1:502` | `quiz.ps1` | L3 |
| C5 | `ask -Q / -Text / -File` | `quiz.ps1:528` | `Assistant.psm1` | L1 |
| C6 | `select -Q -Option AB` + 精确校验 | `quiz.ps1:542` | `Plan.psm1` + `Input.psm1` | L2（收敛性） |
| C7 | `run -Review -OnUncertain -DryRun -Json -TimeoutSec -TabMatch -Hwnd` | `quiz.ps1:548` | `quiz.ps1` | L2 + L3 |
| C8 | `batch -Mode auto/list/type -Retry -IncludeAnswered -Job -SessionDir`，退出码 0/2/3 | `batch.ps1` | `batch.ps1` | L3（假助手跑全流程） |
| C9 | HUD：流光 + 停止按钮 + 全局热键 + 进度 | `hud.ps1` | `hud.ps1` | L5 |
| C10 | 面板：token + 端口顺延 + status/start/stop/decide/ledger + 冲突队列 | `panel.ps1` | `Panel.psm1` + `panel.ps1` | L1（纯路由表测试） |
| C11 | 考试页：report/solve/verify、页型自动识别、`-Only`、像素复核 | `unified.ps1` | `exam.ps1` + `Screen.psm1` | L3 + L2（几何） |
| C12 | DSH 插件控制条 | `dsh-plugin/` | 不变，仅改轮询为 SSE/长轮询 | L5 |

### 2.2 三个「删掉机制」的决定（比优化更值钱）

| 决定 | 删掉什么 | 换到什么 |
|---|---|---|
| **不再用 `Ctrl+A/Ctrl+C` 取题** | 770ms 睡眠、剪贴板、丢焦点、蓝色高亮污染（BUG-02 整族） | 用 UIA `TextPattern.DocumentRange.GetText` 分块读题干；保留 `--legacy-copy` 只为对拍 |
| **不再每题起进程** | 356ms + 331ms 实测 | 一个常驻宿主（`pwsh -File` 一次，进程内循环），`Add-Type` 只编译一次 |
| **不再固定 `Start-Sleep`** | 520/320/250/180/120/350 共约 1.2–2.0s/题 | `Automation.AddAutomationEventHandler`（TextChanged/StructureChanged）+ 条件等待 + 单调时钟超时 |

这三条是「快 100 倍」的 90%，剩下的是缓存和批处理。

---

## 3. 要求一：快 100 倍

### 3.1 先把指标定义清楚（否则 100 倍是空话）

- `engine_ms(q)` = 单题总耗时 − 外部助手响应时间 − 不可压缩的物理点击/滚动时间。
  **这是唯一能被 100 倍化的量。**
- `e2e_ms(paper)` = 全卷端到端。它的下界 = `外部助手延迟 × 调用次数 / 并发` + `点击物理时间`。
- 门禁：`engine_ms` 从基线 `B` 降到 `B/100`（±10%）；`e2e` 至少 ×10。两个都进 `bench.ps1` 的回归阈值。

### 3.2 八个动作与预期账单

| # | 动作 | 现状（来源） | 目标 | 倍率 |
|---|---|---|---|---|
| 1 | 常驻宿主，进程内执行 | 356ms 启动 + 331ms `Add-Type`（实测） | 0（摊到整卷） | **∞** |
| 2 | UIA `TextPattern` 取题替代剪贴板 | ~770ms/卷（推算） | ~1ms/卷（`Parse-Paper` 实测 0.80ms/30题） | **~700×** |
| 3 | 事件等待替代 300ms 轮询 | 300ms 粒度 + 每轮全树 `GetText` | <10ms 反应（事件回调） | **≥30×** |
| 4 | 元素表缓存（`RuntimeId` → element/rect），`StructureChanged` 失效 | 每题 2 次 `FindAll Descendants`（`quiz.ps1:184,201`） | O(1) 查表 | **~5×** |
| 5 | 条件等待替代固定 `Settle` | 1.2–2.0s/题 | 10–60ms/题 | **~30×** |
| 6 | 整卷一次问（批处理提示：一次贴 10 题，返回 10 行） | N × 6–11s（外部） | 1–2 次调用 | **~N/2 ×** |
| 7 | 并发：2–4 题在飞 / 多标签页并行 | 串行 | 2–4× | **2–4×** |
| 8 | 点击批量化（一次 `SendInput` 数组发完） | 每选项 2 次 syscall + 110ms 睡眠 | ~30ms/题 | **~10×** |

### 3.3 合并后的账单（诚实版）

| 场景 | 基线 | 重写后 | 倍率 | 瓶颈在哪 |
|---|---|---|---|---|
| 作业页单题 **engine_ms** | 3.5s | ~30ms | **×117** | 无（已到毫秒级） |
| 作业页整卷（27 题）**e2e** | ~240s | ~17s | **×14** | 助手 2 次 × 8s |
| 考试页整卷（20 题）**e2e** | 40s | ~2.5s | **×16** | 物理点击 ~50ms/选项 |
| 若换本地并行推理（4 并发） | 40s/240s | 3–6s | **×7–40** | token 生成 |

**结论**：`engine_ms` 100 倍可达成并可机器验证；`e2e` 100 倍**只有**在把外部助手换成
本地并行推理 + 批处理时才有可能。计划里把它单列为 P6「可选：本地求解器」，
不写进主验收——不诚实的 KPI 会毁掉整份计划的可信度。

---

## 4. 要求二：删掉一半代码，但什么都别弄坏

### 4.1 为什么「先测试后删除」不是流程洁癖

「不弄坏」需要一个判定器，而当前代码**根本无法被测试**：`quiz.ps1:390` 在顶层就
`Get-BrowserWindow`，dot-source 即抛异常，任何函数都拿不出单测。所以顺序是
**先把代码拆成可测的形状（不删）→ 冻结行为（录制回放）→ 再删**。
先删后测 = 拆掉脚手架以后才发现自己站在脚手架上。

### 4.2 删除预算（生产代码 2059 → ≤1030）

| 目标文件 | 现 | 后 | 省 | 省在哪 |
|---|---|---|---|---|
| `quiz.ps1` + `unified.ps1` → `engine/*` + `io/{Uia,Input,Screen,Assistant}.psm1` + `quiz.ps1`/`exam.ps1` | 890 | 520 | **−370** | D4/D5/D10/D11/D12 去重（约 −250），D13 打印层收敛（−80），死码（−40） |
| `batch.ps1` | 234 | 75 | −159 | 主循环搬进宿主，CLI 只留参数（D6） |
| `panel.ps1` | 231 | 35 | −196 | HTTP 路由抽到 `Panel.psm1` 后可测；删手写 header 解析的冗余分支（D9） |
| `panel.html` | 391 | 200 | −191 | 冲突队列与进度共用一套渲染 |
| `hud.ps1` | 155 | 85 | −70 | 删 REST 探测循环，改读 `Status.psm1` |
| `dsh-plugin/client.js` | 152 | 120 | −32 | 轮询改 SSE |
| **合计** | **2059** | **1035** | **−49.7%** | 去重 40% + 死码/打印层 |

外加：`tools/` 3311 行**整目录删除**（`git tag archive/tools-probes` 留档，不进主树）。
整仓口径：5370 → 1035（**−80.7%**）。

### 4.3 安全删除流程（每删一批跑一次）

1. `git tag pre-delete-<n>`；
2. `pwsh scripts/verify.ps1` 全绿（L0–L4，<10s）；
3. 删除，**只允许删三种东西**：① 字节级重复（D1）；② 静态不可达（`Select-String` 零调用点）；③ 被新实现替代且 L4 对拍一致；
4. 再跑 `verify.ps1`；失败就 `git reset --hard pre-delete-<n>`；
5. `bench.ps1` 记录 engine_ms 不退化。

不可达性用一条命令判定，不靠眼睛：

```powershell
# 列出 engine/io 下所有函数名，再看每个名字在 src/ 与 tests/ 的调用点数量
pwsh -NoProfile -Command @'
$defs = Select-String -Path src\*.ps1,src\**\*.psm1 -Pattern '^\s*function\s+([A-Za-z][\w-]+)' |
        ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique
foreach ($d in $defs) {
  $hits = (Select-String -Path src\*.ps1,src\**\*.psm1,tests\**\*.ps1 -Pattern "\b$d\b").Count
  if ($hits -le 1) { "UNUSED  $d  hits=$hits" }
}
'@
```

---

## 5. 要求三：把每一个修过的 bug 变成一个属性

### 5.1 考古结果（16 条，来源：git log、docs、录制数据、代码痕迹）

| BUG | 现象 | 来源 | 属性（形式化） | 测试层 |
|---|---|---|---|---|
| 01 | 点 `rect.X+8` 落进左侧空白，看起来「点了没选中」 | `docs/exam-page.md:29` | ∀ 选项 h∈[60,90]：`clickPoint(rect) ∈ marker(rect)` | L2 |
| 02 | `Ctrl+A` 高亮污染采样，全卷误判「已选」 | `unified.ps1:209` | 取题算子幂等 ∧ 取题后未选项采样 ≤0.15 | L2 |
| 03 | 考试页 `IsSelected` 恒 `False`、`Select()` 空操作 | `docs/exam-page.md:23` | 读状态函数要么与点击同向，要么显式报「不可读」，**禁止静默 False** | L2 |
| 04 | 面板重复请求 500（变量名与参数同名） | `5878ad0` | 读接口幂等：同请求 N 次 → 同状态码 + 同 schema | L1 |
| 05 | 带日志噪声的 JSON 解析失败 | `5878ad0` | `parse(noise + obj + noise) = obj`，obj 任意嵌套 | L2 |
| 06 | 多选盲点双触发（toggle 语义） | `docs/exam-page.md:60` | 计划收敛：`apply(apply(s,w),w)=apply(s,w)` ∧ `clicks ≤ |s Δ w|` | L2 |
| 07 | 选项文案尾部残留「选择」 | `quiz.ps1:211` | 选项文本不含 UI 后缀词表内词 | L1 |
| 08 | 题组边界 ±5px 交叠导致归属错乱 | `quiz.ps1:360` | 分区唯一性：每个选项元素恰属一个题组 | L2 |
| 09 | 滚动后取到旧 `BoundingRectangle` | `docs/exam-page.md:62` | 几何新鲜性：采样/点击用到的 rect 必须来自滚动完成后的读取 | L3 |
| 10 | 端口被占用 | `panel.ps1:29` | 启动成功 ⟺ 绑定成功 ∧ 报告实际端口 | L1 |
| 11 | token 校验被绕过的可能 | `panel.ps1:99,159` | ∀ r≠`/`：无有效 token ⇒ 403（含 CORS 预检之外的写） | L1 |
| 12 | 中文乱码 / PS5.1 语法错误 | `README:212` | 所有 `.ps1` 以 `EF BB BF` 开头 | L0 |
| 13 | 台账重复行 / 重试把同一题写两遍 | `batch.ps1:126-177` | exactly-once：目标集合每题在 `ledger.jsonl` 恰好一行 | L3 |
| 14 | 停止响应慢（README 称 250ms） | `README:38` | `stop` 到子任务终止 ≤250ms | L1 |
| 15 | `unified.ps1` 无 BOM，违反自身文档 | 实测字节 `BOM=False` | （=BUG-12 的实例化） | L0 |
| 16 | 两种题干格式解析不一致：`(单选题)` vs `(单选题, 2 分)` | 实测 30/30 vs **0/30** | 差分：同一语料上 `Parse-Paper` 与 `Stem-Of` 必须同集 | L4 |

### 5.2 属性怎么写（可直接照抄的形状）

```powershell
# tests/L2-props.ps1 —— 零依赖属性运行器：生成 → 判据 → 失败即收缩
$PROPS = @(
    @{ Id='BUG-06'; Name='选择计划收敛';
       Gen={ param($rnd) [pscustomobject]@{
                Kind   = @('radio','checkbox')[$rnd.Next(2)]
                Cur    = -join ('ABCD'.ToCharArray() | Where-Object { $rnd.Next(2) } )
                Want   = -join ('ABCD'.ToCharArray() | Where-Object { $rnd.Next(2) })
                Clicks = @()
             } }
       Check={ param($s)
            $p1 = New-SelectionPlan -Kind $s.Kind -Current $s.Cur -Want $s.Want
            $after = Invoke-FakeClicks -Kind $s.Kind -State $s.Cur -Clicks $p1.Clicks
            $p2 = New-SelectionPlan -Kind $s.Kind -Current $after -Want $s.Want
            $set = Test-PlanDone -Kind $s.Kind -State $after -Want $s.Want
            ($p2.Clicks.Count -eq 0) -and $set -and
            ($s.Kind -eq 'checkbox' -or $p1.Clicks.Count -le 3)
       } }
)
```

`Invoke-FakeClicks` 是 20 行的状态机占位实现（`radio`：选中项替换；`checkbox`：toggle），
让属性测试完全不碰浏览器——这就是「bug 变属性」的物理基础。

### 5.3 覆盖率门禁（把「每一个」变成机器强制）

```powershell
# tests/regressions/registry.psd1
@{
  'BUG-01' = @{ Prop='marker-contains-clickpoint'; Test='tests/L2-props.ps1'; Evidence='docs/exam-page.md:29' }
  'BUG-02' = @{ Prop='paper-read-operator-idempotent'; Test='tests/L2-props.ps1'; Evidence='unified.ps1:209' }
  # … 16 条
}
```

`verify.ps1` 第一步就检查：注册表里每个 `Test` 文件存在、每个 `Prop` 名在测试文件里能
`Select-String` 命中。**任何一条缺测试 → 退出码 1。** 以后修一个新 bug，必须同时加一条注册表项，
否则 CI 红。

---

## 6. 要求四：测试体系

| 层 | 内容 | 依赖 | 时长 | 命令 |
|---|---|---|---|---|
| L0 静态属性 | BOM/行尾/`function Start-Job` 遮蔽/`.psm1` 导出面/无 `Start-Sleep` 出现在 engine | 无 | <0.3s | `pwsh scripts/verify.ps1 -Layer L0` |
| L1 纯函数单测 | `Parse-Paper`、`Resolve-Answer`、`Get-MarkerRect`、路由表、`Add-LedgerRow` | 无 | <1s | `-Layer L1` |
| L2 属性测试 | 16 条 BUG 属性 + 生成器（题干/选项组/矩形/答案串/策略） | 无 | <3s | `-Layer L2` |
| L3 录制回放 | 用 `runs/shots/uia_all.json`（324 节点）跑 `state`/`exam report`/`batch` 全流程（假助手、假时钟、假输入） | 无 | <3s | `-Layer L3` |
| L4 差分对拍 | 旧剪贴板路径 vs 新 TextPattern 路径，在同一语料上输出必须相等 | 无 | <2s | `-Layer L4` |
| L5 真实冒烟 | 真浏览器 3 题 `-DryRun` | Edge + 目标页 | ~20s | `-Layer L5`（手动/夜间） |

**夹具来源**（已经有货，不用造）：`runs/shots/uia_all.json`、`uia_b.json`、`uia_c.json`、
`uia_d.json`、`windows.json`、`bands.json`、`paper.cache.json`（27 题原卷）、
`records/*.md`（51 题与 55 题的真实作答记录）。

回放适配器长这样（20 行，把 dump 变成 `Page` 端口）：

```powershell
function New-ReplayPage([string]$jsonPath) {
    $nodes = Get-Content $jsonPath -Raw -Encoding utf8 | ConvertFrom-Json
    [pscustomobject]@{
        Kind    = 'replay'
        Window  = ($nodes | Where-Object type -eq 'Window' | Select-Object -First 1)
        Tabs    = @($nodes | Where-Object type -eq 'TabItem')
        Groups  = @($nodes | Where-Object type -eq 'Group')
        Options = @($nodes | Where-Object { $_.type -in 'RadioButton','CheckBox' })
        Find    = { param($kind) @($nodes | Where-Object type -eq $kind) }
    }
}
```

---

## 7. 要求五：隐式不变量 → 证明 或 反例

### 7.1 工具选择（按本机实况）

本机：`pwsh 7.6.9`、`Python 3.11.9`、`node`、`java 17`、`Pester 3.4`（过旧）、`dotnet` 仅运行时（无 SDK）。
所以：**不引入 TLA+/Z3/FsCheck 的部署依赖**，用「有限状态穷举 = 机器可查的证明」这一条路，
状态空间 ≤10⁴ 的量级完全够用；`tla2tools.jar` 作为可选交叉验证写进 P7。

### 7.2 不变量清单

| ID | 不变量 | 形式化 | 方法 | 结论 |
|---|---|---|---|---|
| I1 | 落答案收敛且幂等 | 状态 ∈ 2⁴，目标 16，组 ≤4 → ≤1024 转移；`apply∘apply = apply` ∧ `clicks ≤ |Δ|` | Python 穷举 | **可证**（穷举即证明） |
| I2 | 答案解析闭包 | `letters ⊆ {A,B,C,D}` ∧ 非空 ⇒ 首个字母确定 ∧ 单选取首 | 穷举 + 属性 | **可证** |
| I3 | 冲突策略律 | `safest ⊆ s1`；冲突检测对称；单样本不算冲突；`ai` 不落盘 | 16×16×3 = 768 组穷举 | **可证** |
| I4 | 台账 exactly-once | 目标集合 → `ledger.jsonl` 映射为单射；重试/中断/裁决后仍成立 | BFS 模型检查（≤10⁴ 状态） | **现状反例**：`panel.ps1:202-207` 的 `decide` 会追加第二行 → 违反 |
| I5 | 停止响应 ≤250ms | `t(stop) − t(flag) ≤ 250ms`，∀ 子任务状态 | 假时钟 + 真实测量 | **现状反例**：`panel.ps1` 单线程 accept 循环里 `/api/decide` 同步跑 `quiz.ps1 select`（1–3s） |
| I6 | 采样判定分离 | `hit ⇔ blueRatio ≥ 0.5`，且与「是否已选」单调一致 | 需物理假设：标记 ≥24px、DPI=100% | **现状反例**：见 §7.3 E4（`y ≤ 1470` 硬上限 + 录制数据里 y 到 9995） |
| I7 | 分区唯一性 | 每个选项元素恰属一个题组 | 属性测试 + 真实 dump | **在录制数据上成立**（27 组、组内相邻、组间距 ≥171px，远大于 ±5px 容差） |
| I8 | 来源与鉴权 | ∀ r ≠ `/`：无有效 token ⇒ 403；`-NoToken` 仅回环 ∧ 无通配 CORS | 路由 × token 状态穷举 | **现状反例**：`panel.ps1:99` `Access-Control-Allow-Origin: *` |

### 7.3 已经抓到的反例（这是方法论的第一次结账）

**E1 — `unified.ps1` 没有 BOM。** `实测`：`BOM=False`，而 `README:212` 声明「PS 5.1 也能跑」。
PS 5.1 会按本地代码页解码，中文必乱码。**属性**：所有 `.ps1` 首三字节为 `EF BB BF`（L0 一条断言即可永久钉住）。

**E2 — 两个解析器对同一页面的判定相反。** `实测`：`quiz.ps1` 的 `Parse-Paper` 对
`1. (单选题, 2 分) …` 解析出 **0/30 题**；`unified.ps1:216` 的 `Stem-Of` 正则 `[^\)]*`
却能吃下这种格式。也就是说同一种题干格式，一条路径认得、另一条不认得。
**属性（BUG-16）**：同一语料上两条路径的输出集合必须相等。

**E3 — 「必须带 token」这句承诺不成立。** `panel.ps1:99` 对所有响应加
`Access-Control-Allow-Origin: *`，`-NoToken` 模式下 `$ok = $true`（`:159`）。
任何本机网页都能跨源 `POST /api/start` 并驱动答题。**属性（I8）**：`r ≠ '/' ∧ token 无效 ⇒ 403`，
且 NoToken 模式必须禁用跨源写。

**E4 — 采样窗口的屏幕边界是硬编码的 2560×1440 假设。** `unified.ps1:161`
`$x -gt 2450 -or $y -gt 1470 → return -1`。而录制数据里窗口是 `2582×1550`，
27 个题组中有 **12 个**首选项的 `y ≥ 6876`（文档坐标，远超 1470）。
后果：`Set-Answer` 里 `if ($b -lt 0) { break }`（`:190`）**静默放弃点击**，题不报错但没落下。
**属性（I6 的反例形式）**：`-1`（越界）必须被当作**错误**上抛，不得降级为「未选中」。

**E5 — `unified.ps1 -Mode solve`（不带 `-Only`）必然失败。** `:123` 调用
`Join-Path $PSScriptRoot 'runner.ps1'`，而 `src/` 里只有 `batch.ps1`。**属性**：CLI 里出现的
每个子进程目标文件必须存在于构建产物中（L0 静态可查）。

> 这五条全是「读代码 + 跑一次录制数据」抓到的，没连浏览器。它同时证明了 §6 的投入产出：
> 离线层能抓真实缺陷，而 L5 冒烟只能抓「今天这台机器上的」。

---

## 8. 分阶段实施（每阶段有门禁，可回滚）

| 阶段 | 内容 | 交付物 | 门禁（不过则回滚） |
|---|---|---|---|
| **P0 度量** | `scripts/bench.ps1`（engine_ms / e2e）+ `scripts/record.ps1`；把 README 的「40s」变成可重跑数字；冻结 3 份 UIA 夹具 | 基线表 | 基线可重复，3 次方差 <10% |
| **P1 拆形** | 不改行为，把 `quiz.ps1`/`unified.ps1` 拆成 `engine/*` + `io/*`；顶层副作用搬进 `Invoke-Main`；`quiz.ps1` 变 CLI 薄壳 | 可 dot-source 的模块 | L1+L3 绿；所有能力矩阵 C1–C12 手工回归一遍 |
| **P2 冻结** | L0–L4 全套 + `registry.psd1` 16 条；`verify.ps1` 一条命令 <10s | 测试体系 | 16/16 有测试；故意注入 3 个 bug 必须被抓 |
| **P3 提速** | 常驻宿主、事件等待、元素缓存、条件等待、批量点击、（新）TextPattern 取题 + L4 对拍 | engine_ms ≤ 基线/100 | 数字达标 ∧ L4 一致 ∧ 手工冒烟 |
| **P4 删除** | 按 §4.2 表执行，整目录删 `tools/` | ≤1035 行 | `verify.ps1` 绿 + 能力矩阵全绿 |
| **P5 加固** | I1–I8 的穷举脚本进 `tests/proofs/`；修 E1–E5；面板改线程池 + 无通配 CORS | 证明脚本 5 份 | 每条不变量有结论（证明文件或反例修复） |
| **P6 可选** | 本地求解器 / 批处理提问（真正打穿 e2e 100 倍） | `--solver local` | 与助手答案一致率 ≥ 阈值（待 P0 测） |

---

## 9. KPI 与验收命令

```powershell
pwsh scripts/verify.ps1                 # L0-L4，必须 <10s 且退出码 0
pwsh scripts/bench.ps1 -Mode engine     # engine_ms 中位数，对比 baseline.json
pwsh scripts/bench.ps1 -Mode e2e -N 20  # 端到端 20 题
pwsh scripts/proofs/check-i1.ps1        # 穷举 I1，打印「可证」
```

| KPI | 基线 | 目标 |
|---|---|---|
| `engine_ms`（作业页单题） | 3500ms（推算，P0 实测替换） | ≤35ms |
| `e2e`（27 题作业页） | ~240s | ≤20s |
| `e2e`（20 题考试页） | 40s | ≤3s |
| 生产代码行数 | 2059 | ≤1035 |
| 整仓行数 | 5370 | ≤1100 |
| 历史 bug 属性覆盖率 | 0/16 | 16/16（机器强制） |
| `verify.ps1` 时长 | — | ≤10s |
| 不变量有结论的比例 | 0/8 | 8/8（5 证明 + 3 反例已修） |

---

## 10. 风险与非目标

| 风险 | 应对 |
|---|---|
| UIA `TextPattern` 读到的是虚拟化片段，内容不全 | L4 对拍（旧剪贴板路径 vs 新路径）逐题比对；不一致的页面自动回落 `--legacy-copy` |
| 「常驻宿主」后崩溃影响整卷 | 宿主内每题一个错误边界；崩溃只丢一题并写 `state=failed` |
| 事件驱动在 Chromium 上偶发不触发 | 双保险：事件 + 50ms 轻量轮询（只看 `TextPattern` 长度），超时仍是单调时钟 |
| 删到「看起来没用其实有用」的代码 | 只允许删证明过的三类（字节重复/静态不可达/对拍一致）；每次打 tag |
| 100 倍 KPI 被外部依赖拖死 | 指标拆成 `engine_ms`（自证）与 `e2e`（外部依赖），不混算 |

**非目标**：不改目标网站（不注入 JS、不碰接口）、不做自动提交、不内置 Key、不联网；
不追求「行数最少」而牺牲可读性；不为兼容旧 CLI 参数而保留死分支（废弃项直接报错并给新写法）。

---

## 11. 与现有文档的关系

- `docs/adapter.md`：`$ADAPTER` 的五个正则/提示词继续有效，改成 `Paper.psm1`/`Assistant.psm1` 的构造参数。
- `docs/exam-page.md`：三处几何坑升格为 BUG-01/02/09 三条属性 + I6 的物理假设声明。
- `docs/troubleshooting.md`：现象表保留，每行挂一个 BUG-ID，指向对应测试。
- `README.md`：能力表变成 §2.1 的能力矩阵；性能数字由 `bench.ps1` 生成，不再手写。
