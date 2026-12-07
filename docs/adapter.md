# 适配其他作业平台

`quiz.ps1` 里所有与平台相关的字面量都集中在顶部的 `$ADAPTER`，其余代码与平台无关。

```powershell
$ADAPTER = @{
    GroupNamePattern       = '^题目\s*(\d+)\s*\.'   # 题目分组元素的命名规则
    QuestionTypesPattern   = '单选题|多选题|判断题|填空题|简答题'  # 题干里的题型标记
    SidebarInputHint       = '请输入你想问的'        # 侧边栏输入框占位文字
    ExtensionButtonPattern = '问答|提问|助手|解题|搜索'        # 工具栏扩展按钮的命名关键字
    AnswerMarkers          = '正确答案是|答案是|答案[：:]'
}
```

## 怎么确定这几个值

用 UI Automation 把页面的无障碍树打出来看即可，不需要抓包也不需要读源码：

```powershell
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$AE = [System.Windows.Automation.AutomationElement]
$root = $AE::FromHandle((Get-Process msedge | Where-Object MainWindowHandle | Select-Object -First 1).MainWindowHandle)
$doc = $root.FindFirst('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty,[System.Windows.Automation.ControlType]::Document)))
$doc.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty,[System.Windows.Automation.ControlType]::Group))) |
    ForEach-Object { $_.Current.Name } | Select-Object -First 40
```

### 1. `GroupNamePattern`
找「每道题一个容器」的那种分组元素，看它的 `Name` 长什么样。
把数字部分改成捕获组 `(\d+)`，其余用正则转义。例如 `Name` 是 `题目 7. ` → `'^题目\s*(\d+)\s*\.'`。

> 题目块必须能按题号排序，否则 `select -Q n` 无法定位。

### 2. `QuestionTypesPattern`
取题文本里每道题前面的题型标记，用 `|` 连接。判断题和填空题的措辞各平台不同，按实际文本填。

### 3. `SidebarInputHint`
侧边栏输入框的占位文字。`quiz.ps1` 用它来定位输入框（模糊匹配 `*关键字*`）。

### 4. `ExtensionButtonPattern`
浏览器工具栏上该扩展按钮的无障碍名称关键字。`quiz.ps1 sidebar` 靠它点开侧边栏。

### 5. `AnswerMarkers`
回答里"答案在这里"的标记前缀，用于轮询判定。只要覆盖该助手的常见措辞即可。

## 取题格式

`Parse-Paper` 按「题号. (题型) 题干」+「A/B/C/D」的通用结构解析。如果你的平台复制出来的文本格式差异很大，改 `Parse-Paper` 里的两条正则：

```powershell
# 题目头
'^\s*(\d{1,2})\s*[\.、]\s*[\(（]\s*(' + $ADAPTER.QuestionTypesPattern + ')\s*[\)）]\s*(.*)$'
# 选项
'^([A-D])\s*[\.、]?\s*(.+)$'
```

## 自检

改完之后：

```powershell
.\quiz.ps1 doctor        # 应能看到题目块数量与题号范围
.\quiz.ps1 paper         # 应能列出全部题目与选项
.\quiz.ps1 state         # 应能看到每题已选状态
```

三项都正常，就说明适配完成。