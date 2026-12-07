@{
    'BUG-01' = @{
        Prop     = 'marker-contains-clickpoint'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'docs/exam-page.md:29 点 rect.X+8 落进左侧空白'
        Property = '∀ h∈[60,90]：点击点 ∈ 标记采样矩形'
    }
    'BUG-02' = @{
        Prop     = 'fresh-page-state-zero'
        Test     = 'tests/L3-replay.ps1'
        Evidence = 'src/unified.ps1:209 Ctrl+A 蓝色高亮污染像素采样'
        Property = '取题不得携带选中态：未答页面读出的已选集合 = ∅'
    }
    'BUG-03' = @{
        Prop     = 'unknown-band-explicit'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'docs/exam-page.md:25 IsSelected 恒 False、Select 空操作'
        Property = '读状态三值全函数；中间带必须 unknown，不得静默降级为 off'
    }
    'BUG-04' = @{
        Prop     = 'idempotent-read'
        Test     = 'tests/L1-unit.ps1'
        Evidence = 'git 5878ad0 面板重复请求 500（变量名与参数同名）'
        Property = '读接口幂等：同一文件连读 N 次结果相同'
    }
    'BUG-05' = @{
        Prop     = 'batch-answer-noise'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'git 5878ad0 带日志噪声的 JSON 解析失败'
        Property = '解析器必须对噪声行免疫，只拾取合法行'
    }
    'BUG-06' = @{
        Prop     = 'plan-convergence'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'docs/exam-page.md:60 多选盲点双触发（toggle 语义）'
        Property = 'apply∘apply = apply ∧ 点击次数 = |Want \\ Current|'
    }
    'BUG-07' = @{
        Prop     = 'option-text-normalization'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'src/quiz.ps1:211 选项文案尾部残留「选择」'
        Property = '归一化后不含 UI 后缀、不以字母开头、无首尾空白'
    }
    'BUG-08' = @{
        Prop     = 'option-partition'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'src/quiz.ps1:360 题组边界 ±5px 交叠'
        Property = '每个选项恰属一个题组（分区）'
    }
    'BUG-09' = @{
        Prop     = 'geometry-inside-window'
        Test     = 'tests/L3-replay.ps1'
        Evidence = 'docs/exam-page.md:62 滚动动画未结束就取 BoundingRectangle'
        Property = '可见区几何必须落在窗口内；越界必须显式抛错'
    }
    'BUG-12' = @{
        Prop     = 'utf8-bom'
        Test     = 'tests/L0-static.ps1'
        Evidence = 'README.md:212 要求 UTF-8 with BOM'
        Property = '所有 .ps1/.psm1 首三字节为 EF BB BF'
    }
    'BUG-13' = @{
        Prop     = 'ledger-exactly-once'
        Test     = 'tests/L2-props.ps1'
        Evidence = 'src/batch.ps1:126 重试把同一题写两遍'
        Property = '目标集合 → 台账题号集合是单射（合并后无重复）'
    }
    'BUG-14' = @{
        Prop     = 'stop-latency'
        Test     = 'tests/L1-unit.ps1'
        Evidence = 'README.md:38 承诺 250ms 内中断'
        Property = '停止信号从出现到被检测 ≤ 300ms'
    }
    'BUG-15' = @{
        Prop     = 'utf8-bom'
        Test     = 'tests/L0-static.ps1'
        Evidence = 'src/unified.ps1 实测 BOM=False（违反自身文档）'
        Property = '所有 .ps1/.psm1 首三字节为 EF BB BF'
    }
    'BUG-16' = @{
        Prop     = 'header-format-parity'
        Test     = 'tests/L2-props.ps1'
        Evidence = '实测 Parse-Paper 对 "(单选题, 2 分)" 返回 0/30 题'
        Property = '同一语料：Parse-Paper 题号集合 = Get-StemMap 键集合'
    }
    'BUG-17' = @{
        Prop     = 'stop-flag-exit-3'
        Test     = 'tests/L6-host.ps1'
        Evidence = 'P3 首轮：host 未导入 io/Control，停止信号被静默忽略，退出码恒为 0'
        Property = '停止标志存在 ⇒ 宿主必须在第一道题前中止并以 3 退出'
    }
    'BUG-18' = @{
        Prop     = 'param-shadow'
        Test     = 'tests/L0-static.ps1'
        Evidence = 'P2 首轮：[string]$Want 与局部 $want 是同一变量，@(''A'',''C'') 被静默转成 "A C"'
        Property = '函数内不得存在「与参数同名、只差大小写」的赋值（AST 判定）'
    }
    'BUG-19' = @{
        Prop     = 'group-by-container'
        Test     = 'tests/L3-replay.ps1'
        Evidence = '2026-12-07 实时作业页实测选项 DOM 顺序为 C,B,D,A；「遇到 A 开新组」把 26 题切成 28 题、且组内字母重复'
        Property = '有题目容器时必须以容器包含关系分组；同一份数据用字母序分组必须给出不同（错误）结果'
    }
    'BUG-20' = @{
        Prop     = 'offscreen-unknown'
        Test     = 'tests/L1-unit.ps1'
        Evidence = '2026-12-07 实时点击 Q11：题目在 y=5346，GDI 截到屏幕外黑像素→蓝色占比 0→被报成「未答」'
        Property = '采样区域出屏 ⇒ 必须返回 unknown，禁止降级为 off（与 E4 的 -1 同族）'
    }
}