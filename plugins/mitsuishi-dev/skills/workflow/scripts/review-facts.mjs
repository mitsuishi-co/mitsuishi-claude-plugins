#!/usr/bin/env node
// 社内の決まりの週 1 回の見直し: 記録から材料を集める（node の標準だけ。依存を足さない）
//   node review-facts.mjs [--days N] [--home <dir>]
//   --days N     数える期間（既定 14 日）
//   --home <dir> ~ の代わりに使うフォルダ（テスト用）
// 出力は ~/.claude/mitsuishi-dev/review/facts-YYYYMMDD.md。そのパスを 1 行で出し、review/last に今日の日付を書く。
// 拾わないもの: 会話の本文・ファイルの中身・コマンドの引数・メモの本文。
//   出すのは識別子・回数・道具の名前・Bash の頭の 1 語・作業場所によらない形にしたパス・メモの題だけ
import { createReadStream, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const PLUGIN_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const TOP = 10;

const args = process.argv.slice(2);
const opt = (name) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
const days = Number(opt('--days') ?? 14);
if (!Number.isInteger(days) || days < 1) {
  console.error('--days は 1 以上の整数');
  process.exit(1);
}
// フックは $HOME に書き、Claude Code の記録は OS のホームに置かれる（ふつうは同じ場所）
const STATE_HOME = opt('--home') ?? (process.env.HOME || homedir());
const CLAUDE_HOME = opt('--home') ?? homedir();
const STATE = join(STATE_HOME, '.claude', 'mitsuishi-dev');
const PROJECTS = join(CLAUDE_HOME, '.claude', 'projects');

const now = new Date();
const since = now.getTime() - days * 86400000;
const half = now.getTime() - (days * 86400000) / 2;
const pad = (n) => String(n).padStart(2, '0');
const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;

const list = (dir) => { try { return readdirSync(dir, { withFileTypes: true }); } catch { return []; } };
const text = (p) => { try { return readFileSync(p, 'utf8'); } catch { return ''; } };
const add = (map, key, n = 1) => map.set(key, (map.get(key) ?? 0) + n);
const ranked = (map) => [...map].sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(String(b[0])));
const cell = (s) => String(s).replace(/[\r\n\t]+/g, ' ').replace(/\|/g, '\\|');
const table = (head, rows) => (rows.length
  ? [`| ${head.join(' | ')} |`, `|${head.map(() => '---').join('|')}|`, ...rows.map((r) => `| ${r.map(cell).join(' | ')} |`)]
  : ['なし']);

// ── 出してよい形にする ──

// コマンドの頭の 1 語（引数は出さない。変数の代入は値が入るので語を出さない）
function headWord(cmd) {
  const w = String(cmd ?? '').trim().split(/\s+/)[0] ?? '';
  if (w.includes('=')) return '(変数の代入)';
  const b = w.replace(/^["'(]+|["')]+$/g, '').split(/[\\/]/).pop() ?? '';
  return /^[A-Za-z0-9._+-]{1,40}$/.test(b) ? b : '(その他)';
}

// 日時・通し番号の付いた名前はまとめる
function collapse(seg) {
  if (/^[A-Za-z]--/.test(seg)) return '<project>';
  const ext = /\.[A-Za-z0-9]{1,8}$/.exec(seg)?.[0] ?? '';
  const stem = seg.slice(0, seg.length - ext.length);
  if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(stem) || /^\d{5,}$/.test(stem)) return `*${ext}`;
  const m = /(?:\d{4}-\d{2}-\d{2}|20\d{6})/.exec(stem);
  return m ? `${stem.slice(0, m.index)}*${ext}` : seg;
}

// 作業場所（.git のあるフォルダ）。消えた worktree などは分からないので null
function repoRoot(p) {
  let d = dirname(p);
  for (let i = 0; i < 64 && d !== dirname(d); i++) {
    if (existsSync(join(d, '.git'))) return d.replace(/\\/g, '/');
    d = dirname(d);
  }
  return null;
}

// 対象のパスを作業場所によらない形（<wt>/上位フォルダ/…/ファイル名）にする。利用者の名前が出る上の部分は落とす
function shortPath(raw) {
  const p = raw.replace(/\\/g, '/');
  let prefix = '<wt>';
  let rest;
  let m;
  if ((m = /\/(?:\.claude\/)?worktrees\/[^/]+\/(.+)$/.exec(p)) || (m = /^.*\/scratchpad\/(.+)$/.exec(p))) {
    if (/\/scratchpad\//.test(p) && !/worktrees\//.test(p)) prefix = '<tmp>';
    rest = m[1];
  } else {
    const home = /^(?:[A-Za-z]:|\/[A-Za-z])?\/(?:Users|home)\/[^/]+\/(.+)$/.exec(p);
    const root = repoRoot(p);
    if (home && /^\.claude(\/|\.json$)/.test(home[1])) { prefix = '~'; rest = home[1]; }
    else if (root && p.startsWith(`${root}/`) && !/^(?:[A-Za-z]:)?\/(?:Users|home)\/[^/]+$/.test(root)) rest = p.slice(root.length + 1);
    else if ((m = /\/((?:\.gstack|\.claude|\.git|CLAUDE-SECURITY-[^/]*)\/.+)$/.exec(p))) rest = m[1];
    else { prefix = '…'; rest = p.split('/').filter(Boolean).slice(-2).join('/'); }
  }
  let segs = rest.split('/').filter(Boolean).map(collapse);
  if (segs.length > 3) segs = [segs[0], segs[1], '…', segs[segs.length - 1]];
  return [prefix, ...segs].join('/');
}

// hooks.log の「対象」の列を、道具ごとに出してよい形にする（出せないものは空）
function target(tool, raw) {
  if (!raw || raw === '-') return '';
  if (tool === 'Bash') return headWord(raw);
  if (/^(Edit|Write|MultiEdit|NotebookEdit)$/.test(tool)) return shortPath(raw);
  return /^[A-Za-z0-9_:.= -]{1,80}(（定義）)?$/.test(raw) ? raw : '';
}

// ── フックの記録（hooks.log） ──
const hookIds = new Map(); // 識別子 → { n, first, second, targets }
const everSeen = new Set();
for (const line of text(join(STATE, 'hooks.log')).split('\n')) {
  const [ts, , id, tool, raw] = line.replace(/\r$/, '').split('\t');
  if (!/^MITSUISHI-[A-Z]+(-[A-Z0-9]+)?$/.test(id ?? '')) continue;
  everSeen.add(id);
  const t = Date.parse(ts.replace(/([+-]\d\d)(\d\d)$/, '$1:$2'));
  if (!(t >= since)) continue;
  if (!hookIds.has(id)) hookIds.set(id, { n: 0, first: 0, second: 0, targets: new Map() });
  const e = hookIds.get(id);
  e.n++;
  if (t < half) e.first++; else e.second++;
  if (!id.startsWith('MITSUISHI-FAIL')) {
    const s = target(tool, raw);
    if (s) add(e.targets, s);
  }
}

// ── 登録されているフックの識別子 ──
const defined = new Map(); // 識別子 → フックの名前
try {
  const conf = JSON.parse(text(join(PLUGIN_ROOT, 'hooks', 'hooks.json')));
  for (const entry of Object.values(conf.hooks).flat()) {
    for (const h of entry.hooks) {
      const name = /hooks\/([A-Za-z0-9_-]+)/.exec(h.command)?.[1];
      if (!name) continue;
      for (const [id] of text(join(PLUGIN_ROOT, 'hooks', name)).matchAll(/MITSUISHI-(?!FAIL)[A-Z]+-\d+/g)) defined.set(id, name);
    }
  }
} catch { /* hooks.json を読めなければ空 */ }

// ── メモの再発（題と回数だけ） ──
const memos = new Map(); // ファイル名 → { title, n }
const recur = (s) => Math.max(0, ...[...s.matchAll(/(\d+)\s*回再発/g)].map((m) => Number(m[1])));
function memo(key, title, n) {
  const e = memos.get(key) ?? { title: '', n: 0 };
  memos.set(key, { title: title || e.title, n: Math.max(n, e.n) });
}
for (const project of list(PROJECTS)) {
  const dir = join(PROJECTS, project.name, 'memory');
  for (const f of list(dir)) {
    if (!f.isFile() || !f.name.endsWith('.md')) continue;
    const body = text(join(dir, f.name));
    if (f.name === 'MEMORY.md') {
      for (const line of body.split('\n')) {
        const n = recur(line);
        const m = /\[([^\]]+)\]\(([^)]+)\)/.exec(line);
        if (n && m) memo(basename(m[2], '.md'), m[1].replace(/\s*[(（][^)）]*回再発[^)）]*[)）]?/g, '').trim().slice(0, 60), n);
      }
    } else {
      const n = recur(body);
      if (n) memo(basename(f.name, '.md'), '', n);
    }
  }
}

// ── 会話の記録（期間内に更新されたものを 1 行ずつ） ──
function transcripts(dir, out = []) {
  for (const f of list(dir)) {
    const p = join(dir, f.name);
    if (f.isDirectory()) { if (f.name !== 'memory') transcripts(p, out); }
    else if (f.name.endsWith('.jsonl')) {
      try { if (statSync(p).mtimeMs >= since) out.push(p); } catch { /* 消えた */ }
    }
  }
  return out;
}

const blocked = new Map(); // 識別子 → { n, retry }
const refused = new Map(); // 「道具（頭の 1 語）」 → 回数
const seenCalls = new Set(); // 同じ会話の写しを 2 度数えない
const seenResults = new Set();
const resultText = (c) => (typeof c === 'string' ? c : Array.isArray(c) ? c.map((x) => x?.text ?? '').join('') : '');

async function scan(file) {
  const calls = new Map(); // tool_use_id → { name, head }
  let watching = []; // 止められた直後の呼び出し
  const lines = createInterface({ input: createReadStream(file, 'utf8'), crlfDelay: Infinity });
  for await (const line of lines) {
    if (!line.includes('"tool_use"') && !line.includes('"tool_result"')) continue;
    let j;
    try { j = JSON.parse(line); } catch { continue; }
    const content = j?.message?.content;
    if (!Array.isArray(content) || Date.parse(j.timestamp) < since) continue;
    for (const c of content) {
      if (c?.type === 'tool_use') {
        calls.set(c.id, { name: c.name, head: c.name === 'Bash' ? headWord(c.input?.command) : '' });
        if (seenCalls.has(c.id)) continue;
        seenCalls.add(c.id);
        for (const w of watching) {
          if (w.tool === c.name) blocked.get(w.id).retry++;
          w.left--;
        }
        watching = watching.filter((w) => w.left > 0);
      } else if (c?.type === 'tool_result' && c.is_error && !seenResults.has(c.tool_use_id)) {
        seenResults.add(c.tool_use_id);
        const body = resultText(c.content);
        const call = calls.get(c.tool_use_id);
        const hook = /^(?:PreToolUse:\S+ hook error: )?\[(MITSUISHI-[A-Z]+-\d+)\]/.exec(body)?.[1];
        if (hook) {
          if (!blocked.has(hook)) blocked.set(hook, { n: 0, retry: 0 });
          blocked.get(hook).n++;
          if (call) watching.push({ id: hook, tool: call.name, left: 3 });
          continue;
        }
        const denied = j.toolDenialKind
          ? j.toolDenialKind !== 'cancelled'
          : /^(The user doesn't want to proceed|Permission (for|to) [^\n]{0,80}denied)/.test(body);
        if (denied) add(refused, call ? (call.head ? `${call.name}（${call.head}）` : call.name) : '(不明)');
      }
    }
  }
}

const files = transcripts(PROJECTS);
for (const f of files) {
  try { await scan(f); } catch { /* 読めない記録は飛ばす */ }
}

// ── 出力 ──
const ids = [...hookIds].sort((a, b) => b[1].n - a[1].n);
const out = [
  `# 決まりの見直しの材料（${ymd(new Date(since))}〜${ymd(now)}、${days} 日）`,
  '',
  '## フックの記録（hooks.log）',
  '',
  ...table(['識別子', '回数', '前半', '後半'], ids.map(([id, e]) => [id, e.n, e.first, e.second])),
];
for (const [id, e] of ids) {
  if (!e.targets.size) continue;
  out.push('', `### ${id} の対象（上位 ${TOP} 件）`, '', ...table(['対象', '回数'], ranked(e.targets).slice(0, TOP)));
}
const resolved = ids.filter(([, e]) => e.first && !e.second).map(([id, e]) => [id, e.first]);
const never = [...defined].filter(([id]) => !everSeen.has(id));
out.push(
  '', '## 解決済みの候補（期間の前半にはあり、後半は 0 回）', '', ...table(['識別子', '前半の回数'], resolved),
  '', '## 記録に一度も無いフック', '', ...table(['識別子', 'フック'], never),
  '', '## メモの再発', '',
  ...table(['メモ', '回数'], [...memos].sort((a, b) => b[1].n - a[1].n).map(([key, e]) => [e.title || key, e.n])),
  '', `## 会話の記録（${files.length} ファイル）`, '',
  '### フックに止められた回数（打ち直しは推定: 直後の 3 回の呼び出しで同じ道具を使った回数）', '',
  ...table(['識別子', '回数', '打ち直し（推定）'], [...blocked].sort((a, b) => b[1].n - a[1].n).map(([id, e]) => [id, e.n, e.retry])),
  '', '### 許可を断られた呼び出し', '',
  ...table(['道具（Bash は頭の 1 語）', '回数'], ranked(refused)),
  '',
);

const reviewDir = join(STATE, 'review');
mkdirSync(reviewDir, { recursive: true });
const report = join(reviewDir, `facts-${ymd(now).replace(/-/g, '')}.md`);
writeFileSync(report, out.join('\n'));
writeFileSync(join(reviewDir, 'last'), `${ymd(now)}\n`);
console.log(report);
