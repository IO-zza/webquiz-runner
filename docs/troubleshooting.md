# 故障排查

## 启动期

**「未找到 Edge/Chrome 窗口」**
浏览器没开、窗口最小化，或当前只有后台进程。
→ 打开目标页面；或用 `-Hwnd <句柄>` 指定窗口。

**「页面还没加载完（找不到 Document）」**
页面还在加载，或当前标签不是网页。
→ 等两秒重试。

**「题目块数量 0」**
打开的不是目标页，或该平台的 DOM 结构与 adapter 不匹配。
→ 先 `doctor` 看能否识别；再按 `docs/adapter.md` 调 `GroupNamePattern`。

**「找不到侧边栏输入框」**
问答扩展的侧边栏没开着。
→ 点一下工具栏的扩展图标，或执行 `.\quiz.ps1 sidebar`。

## 运行期

**答案为空 / 只有题干**
扩展开着但没返回；或返回格式不在 `AnswerMarkers` 里。
→ 先 `ask -Q n` 看原始回答；再补 `AnswerMarkers`。

**耗时特别长（40 秒以上）**
八成是轮询判定没命中，等到超时。
→ 检查回答文本里的答案标记；必要时调大 `-TimeoutSec` 观察一次。

**「精确匹配: False」**
目标集合与实际选中集合不一致。多选常见于平台把选项做成了两种控件。
→ 脚本已同时支持 `SelectionItemPattern` 与 `TogglePattern`；若仍不一致，用 `select -Q n -Option XY` 手动纠正后看差异。

**抓回来的是别的页面的文字**
`Ctrl+A` 落在了别的窗口上。
→ 脚本已抢焦点；若仍发生，确认目标标签页在前台（可用 `-TabMatch` 指定标题关键字）。

**中文乱码 / 一堆语法错误**
`.ps1` 被存成了 ANSI 或无 BOM 的 UTF-8，Windows PowerShell 5.1 会按本地代码页解码。
→ 另存为 **UTF-8 with BOM**。

## 数据

**重开页面后答案全没了**
该平台把作答保存在当前会话的草稿里，重新打开等于新的一份。
→ 批量跑之前不要关闭或刷新目标标签页。

**台账在哪**
`runs\session_<时间戳>\`：`ledger.jsonl`（逐题）、`ledger.md`（汇总）、`status.json`（进度）、`pending.json`（待裁决）。