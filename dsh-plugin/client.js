/**
 * Client half of the dock bundle.
 * 在对话输入框上方渲染一条紧凑的控制条：状态 · 进度 · 开始/停止。
 * 所有动作都通过本地 HTTP 交给 panel.ps1（默认 http://127.0.0.1:8765）。
 */
window.__ModuleLoader__.load({
  id: 'webquiz-runner-dock',

  factory(require) {
    const React = require('react');
    const h = React.createElement;

    const API = 'http://127.0.0.1:8765';
    const POLL_MS = 1500;

    const S = {
      wrap: {
        display: 'flex', alignItems: 'center', gap: 10,
        padding: '6px 12px', margin: '0 auto 8px', maxWidth: 760,
        border: '1px solid rgba(127,127,127,.28)', borderRadius: 10,
        background: 'rgba(127,127,127,.06)', font: '12px/1.4 system-ui, "Microsoft YaHei UI", sans-serif',
        color: 'inherit', userSelect: 'none',
      },
      dot: (color) => ({
        width: 7, height: 7, borderRadius: '50%', background: color, flex: 'none',
      }),
      label: { opacity: .92, fontVariantNumeric: 'tabular-nums' },
      progress: { opacity: .55, fontVariantNumeric: 'tabular-nums' },
      grow: { flex: 1 },
      btn: (primary) => ({
        border: primary ? '0' : '1px solid rgba(127,127,127,.35)',
        background: primary ? '#4c8dff' : 'transparent',
        color: primary ? '#fff' : 'inherit',
        borderRadius: 7, padding: '3px 10px', font: 'inherit', cursor: 'pointer',
      }),
      link: { opacity: .6, cursor: 'pointer', textDecoration: 'underline', font: 'inherit' },
    };

    function colorOf(st) {
      if (!st) return '#8891a4';
      if (st.phase === 'running') return '#2ecc71';
      if (st.state === 'aborted') return '#e5484d';
      if (st.state === 'needs-agent') return '#e6a23c';
      if (st.state === 'done') return '#4c8dff';
      return '#8891a4';
    }

    function textOf(st) {
      if (!st || st.state === 'idle' || !st.total) return '空闲';
      if (st.phase === 'running') return `运行中 ${st.done}/${st.total} · 第${st.current}题`;
      if (st.state === 'aborted') return `已停止 ${st.done}/${st.total}`;
      if (st.state === 'needs-agent') return `等待裁决 ${st.done}/${st.total}`;
      return `已完成 ${st.done}/${st.total}`;
    }

    function Dock() {
      const [st, setSt] = React.useState(null);
      const [offline, setOffline] = React.useState(false);
      const [pending, setPending] = React.useState(0);
      const [busy, setBusy] = React.useState(false);

      React.useEffect(() => {
        let alive = true;
        async function tick() {
          try {
            const r = await fetch(API + '/api/status', { cache: 'no-store' });
            if (!r.ok) throw new Error('bad status');
            const d = await r.json();
            if (!alive) return;
            setSt(d.status || {});
            setPending((d.pending || []).length);
            setOffline(false);
          } catch {
            if (alive) setOffline(true);
          }
        }
        tick();
        const id = setInterval(tick, POLL_MS);
        return () => { alive = false; clearInterval(id); };
      }, []);

      const running = st && st.phase === 'running';

      async function post(path, body) {
        setBusy(true);
        try {
          await fetch(API + path, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: body ? JSON.stringify(body) : undefined,
          });
        } finally {
          setBusy(false);
        }
      }

      const start = () => post('/api/start', {
        tabMatch: '',
        mode: 'auto',
        questions: [],
        types: [],
        review: { enabled: true, onUncertain: 'safest' },
        retry: 1,
        guard: { glow: true, hotkey: 'Ctrl+Alt+X' },
      });

      const stop = () => post('/api/stop');

      if (offline) {
        return h('div', { style: S.wrap },
          h('span', { style: S.dot('#e5484d') }),
          h('span', { style: S.label }, '作业面板服务未启动'),
          h('span', { style: S.grow }),
          h('span', {
            style: S.link,
            title: '在 src 目录执行：.\\panel.ps1 -NoToken',
            onClick: () => window.open(API, '_blank', 'noopener'),
          }, '如何启动'),
        );
      }

      return h('div', { style: S.wrap },
        h('span', { style: S.dot(colorOf(st)) }),
        h('span', { style: S.label }, textOf(st)),
        pending > 0 ? h('span', { style: { color: '#e6a23c' } }, `· ${pending} 题待裁决`) : null,
        h('span', { style: S.grow }),
        h('button', {
          style: S.btn(!running && !busy),
          disabled: running || busy,
          onClick: start,
          title: '按默认设置跑全部未答题目',
        }, '开始'),
        h('button', {
          style: S.btn(false),
          disabled: !running,
          onClick: stop,
        }, '停止'),
      );
    }

    return {
      inject: ['slots'],
      apply(ctx) {
        ctx.slots.inject('conversation.composer.dock', () => ctx.slots.register({
          name: 'conversation.composer.dock',
          id: 'webquiz-runner-dock',
          order: 4,
        }, Dock));
      },
    };
  },
});