<p align="center">
  <img src="assets/cover.jpg" alt="webquiz-runner —— 取题 / 查询 / 复核 / 落答案 / 台账" width="760">
</p>

# webquiz-runner

把「在线作业页」变成可脚本操作、可批量、可审计的答题流水线：**取题 → 逐题查询 → 复核 → 落答案 → 台账**。

全程走浏览器的无障碍树（UI Automation）与剪贴板，**不截图、不做 OCR、不依赖 Python**，Windows 自带的 PowerShell 就能跑。

```
┌────────────┐   UI Automation   ┌──────────────┐
│  作业页     │◄────────────────►│  quiz.ps1    │  取题 / 落答案
│ （浏览器）  │                  │  引擎        │
└────────────┘                  └──────┬───────┘
        ▲                              │
        │ 侧边栏问答                    │ 调度
┌────────────┐                  ┌──────▼───────┐
│ 问答助手    │◄────────────────►│  batch.ps1   │  选题 / 复核 / 台账 / 进度
│ （扩展）    │                  └──────┬───────┘
└────────────┘                         │
                                ┌──────▼───────┐
                                │  panel.ps1   │  图形面板 / hud.ps1 悬浮指示窗
                                └──────────────┘
```

---

## 它能做什么 / 不做什么

**能做**
- 一次 `Ctrl+A`/`Ctrl+C` 取回整卷题干与选项，缓存到本地
- 按「全部未答 / 指定题号 / 按题型」三种范围批量处理
- 同一题问两遍做交叉校验，冲突按你的策略处理
- 多选逐项勾选，落答案后用代码级校验确认「选中的集合 == 目标集合」
- 每题写台账（首次结果、二次结果、最终答案、置信度、耗时）
- 图形面板：填表点开始，冲突题当场裁决
- 角落悬浮指示窗 + 停止按钮 + 全局热键，随时中断（250ms 内）

**不做**
- 不自动点「提交」
- 不碰题目之外的内容
- 不内置任何模型 API Key，也不联网

---

## 前置条件

1. **Windows 10/11**（依赖 UI Automation 与 Win32 输入）
2. **Microsoft Edge 或 Chrome**
3. 浏览器里装好并登录一个**侧边栏问答扩展**（能在页面右侧弹出对话、对题目给出答案的任意扩展）
4. 已打开目标作业页，且已登录
5. 不需要安装任何东西：PowerShell 5.1（系统自带）和 PowerShell 7 都能跑

> 首次使用请在浏览器工具栏点一下该扩展的图标，让侧边栏显示出来并保持开启。

---

## 快速开始

```powershell
cd src

# 1) 自检：能不能看到题目、侧边栏是否就绪
.\quiz.ps1 doctor

# 2) 抓全卷
.\quiz.ps1 paper -Json

# 3) 看一眼答题卡
.\quiz.ps1 state

# 4) 单题跑一遍
.\quiz.ps1 run -Q 3
```

如果提示「禁止运行脚本」：

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

批量：

```powershell
.\batch.ps1 -Mode auto                         # 全部未答
.\batch.ps1 -Mode list -Q 12,13                # 指定题号
.\batch.ps1 -Mode type -Types 判断题            # 按题型
.\batch.ps1 -Mode auto -Review on -OnUncertain safest
```

---

## 考试页（整卷预览）同样支持

作业页靠「题目 N.」文本分组；**考试页**没有题目文本块，选项是原生 `RadioButton`/`CheckBox`，且 UIA 的选中模式在那类页面上是空操作。`unified.ps1` 负责这一支：自动识别页面类型，考试页走「真实鼠标点击 + 标记像素采样复核」，作业页转交 `quiz.ps1`。

```powershell
.\unified.ps1 -Mode report -TabMatch '整卷预览'   # 题数、题型、当前已选
.\unified.ps1 -Mode solve  -TabMatch '整卷预览'   # 取值 → 点击 → 复核
.\unified.ps1 -Mode solve  -Only 3,5,7           # 只重做指定题
.\unified.ps1 -Mode verify -TabMatch '整卷预览'   # 只校验
```

实测：20 题整卷（单选 7 / 多选 7 / 判断 6）40 秒内落定，抽样复核全部一致。三处几何与坑（标记中心 `rect.X+54`、采样窗口 `rect.X+38` 起 36×30、`Ctrl+A` 高亮必须 `{RIGHT}` 清掉）见 [docs/exam-page.md](docs/exam-page.md)。

---

## 图形面板

```powershell
.\panel.ps1
```

浏览器会自动打开 `http://127.0.0.1:8765/?t=<一次性token>`：

- 左侧填任务参数，点「开始」即可，**全程不用跟 AI 对话**
- 冲突题会出现在「冲突队列」，左右对比两个候选答案，点「采用 X」立即落盘
- 实时显示进度、当前题号、计时、每题耗时

面板只在 `127.0.0.1` 监听，且必须带 token 才能调用接口（无 token 返回 403）。

---

## 命令参考

### `quiz.ps1`（单题引擎）

| 命令 | 说明 |
|---|---|
| `doctor` | 自检：窗口、文档、题目块、侧边栏输入框、选项数 |
| `sidebar` | 自动点开侧边栏问答 |
| `paper [-Json] [-Refresh]` | 取整卷；带缓存，题库未变不重复复制 |
| `state [-Json]` | 答题卡：每题题型、已选项、选项文本 |
| `ask -Q n` / `-Text` / `-File` | 只提问，不落答案 |
| `select -Q n -Option AB` | 直接指定答案（支持多选） |
| `run -Q n [-Json] [-DryRun]` | 单题全流程 |

参数：`-Review on|off`、`-OnUncertain searched|ai|safest`、`-TimeoutSec`、`-TabMatch`、`-Hwnd`

### `batch.ps1`（批量）

| 参数 | 说明 |
|---|---|
| `-Mode auto\|list\|type` | 选题范围，默认 `auto` |
| `-Q 12,13` / `-Types 判断题` | 配合 list / type 模式 |
| `-Review on\|off` | 是否二次取样（默认 on） |
| `-OnUncertain searched\|ai\|safest` | 冲突策略（默认 safest） |
| `-Retry n` | 失败重试次数 |
| `-DryRun` | 只取答案不落选项，用于演练 |
| `-IncludeAnswered` | 允许重做已答题 |
| `-NoGuard` | 不启动悬浮指示窗 |
| `-Job job.json` | 用作业描述文件驱动（面板就用的这个） |

退出码：`0` 正常 · `2` 等待裁决 · `3` 被停止。

### `hud.ps1`（指示器）

屏幕角落的玻璃悬浮卡片（自绘 + 分层窗口，不依赖任何外部程序）：半透明玻璃底、圆角与柔和投影、
顶部彩虹渐变强调条（仅活跃状态）、带光晕的状态点、「停止」按钮、胶囊进度条。
置顶、不进任务栏、点击不抢焦点、可按住卡片任意位置拖动。

### `unified.ps1`（统一驱动）

| 参数 | 说明 |
|---|---|
| `-Mode report\|solve\|verify` | 报告 / 落答案 / 只校验 |
| `-Page auto\|exam\|work` | 页面类型，默认自动识别 |
| `-TabMatch '整卷预览'` | 按标签页标题关键字切换并锁定 |
| `-Only 3,5,7` | 只处理指定题号 |
| `-DryRun` | 只取答案不点击 |

考试页的题号顺序固定为「单选组 → 复选组 → 判断组」；判断题用「组内 2 个选项且首个文案含『对』」识别。

---

## 工作原理

1. **取题**：UI Automation 读页面无障碍树拿到「题目分组」与「选项元素」；再 `Ctrl+A`/`Ctrl+C` 把可见全文读进剪贴板解析成结构化题库。
2. **查询**：把题干（含选项）写进侧边栏输入框并回车，轮询文档文本直到出现「答案」标记且文本稳定。
3. **复核**：同一题再问一次（仅题干），两次一致 = 高置信；不一致 = 冲突，按策略处理。
4. **落答案**：单选走 `SelectionItemPattern.Select()`，多选走 `TogglePattern.Toggle()`；落完立刻回读校验。
   > 考试页例外：这两种模式是空操作，`unified.ps1` 改用 Win32 鼠标点击，并用选项标记的像素采样（实心≈0.9 / 空心≈0.05）判断是否选中。
5. **台账**：每题一行 JSONL，末尾生成 Markdown 汇总。

---

## 适配其他平台

所有平台相关的字面量集中在 `quiz.ps1` 顶部的 `$ADAPTER` 里：

```powershell
$ADAPTER = @{
    GroupNamePattern       = '^题目\s*(\d+)\s*\.'
    QuestionTypesPattern   = '单选题|多选题|判断题|填空题|简答题'
    SidebarInputHint       = '请输入你想问的'
    ExtensionButtonPattern = '问答|提问|助手|解题|搜索'
    AnswerMarkers          = '正确答案是|答案是|答案[：:]'
}
```

换平台只改这里。详见 [docs/adapter.md](docs/adapter.md)。

---

## 常见问题

| 现象 | 处理 |
|---|---|
| 找不到浏览器窗口 | 确认页面已打开、窗口非最小化 |
| 题目块数量 0 | 打开的不是目标页，或页面未加载完 |
| 找不到侧边栏输入框 | 点一下工具栏的扩展图标；或用 `quiz.ps1 sidebar` |
| 答案为空 | 扩展开着但没响应；重跑一次或调大 `-TimeoutSec` |
| 中文乱码 / 语法错误 | `.ps1` 必须是 **UTF-8 with BOM** |
| 面板打不开 | 端口被占用会自动顺延，看控制台输出的实际地址 |
| 考试页点了没反应 | 标记在 `rect.X+54`，点 `rect.X+8` 会落进左侧空白 |
| 考试页全卷显示「已选」 | `Ctrl+A` 的蓝色高亮没清，复制后补 `{RIGHT}` |
| 考试页选项读不出状态 | `IsSelected` 恒为 False，只能靠像素采样；见 [docs/exam-page.md](docs/exam-page.md) |

更多见 [docs/troubleshooting.md](docs/troubleshooting.md)。
考试页专项说明见 [docs/exam-page.md](docs/exam-page.md)；实际作答记录与答案要点在 [records/](records/)。

> ⚠️ **重开或刷新作业页会清空未提交的作答**。批量跑之前不要关标签页。

---

## 合规与免责

- 本项目仅供**个人学习与自动化技术研究**，不针对任何特定平台、不包含任何平台的私有接口或密钥。
- 使用前请自行确认目标平台的用户协议与所在机构的学术规范；由此产生的一切后果由使用者自行承担。
- 项目不做自动提交，是否采用答案由使用者决定。
- 代码中不包含账号、Cookie、令牌或任何个人数据。


---

## DSH 客户端插件（可选）

`dsh-plugin/` 把状态与开始/停止做成对话输入框上方的一条控制条：

```
● 运行中 12/27 · 第13题   · 1题待裁决        [开始] [停止]
```

它不直接碰浏览器，只调本地面板服务：

```powershell
cd src
.\panel.ps1 -NoToken      # 插件模式下关掉 token 校验，仍只监听 127.0.0.1
```

安装方式与限制见 [docs/dsh-plugin.md](docs/dsh-plugin.md)。
插件是 `link:` 依赖，仓库目录移动后需重新安装。

## License

MIT © IO-zza