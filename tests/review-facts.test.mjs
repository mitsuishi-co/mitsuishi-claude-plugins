// 決まりの見直しの入口スクリプト（review-facts.mjs）の動作確認。node の標準だけ・一時 HOME・ネットワークに出ない
//   node --test tests/review-facts.test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const SCRIPT = join(ROOT, 'plugins/mitsuishi-dev/skills/workflow/scripts/review-facts.mjs');

const pad = (n) => String(n).padStart(2, '0');
const ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const ago = (days) => new Date(Date.now() - days * 86400000);
// hooks.log の時刻の形（2026-01-02T03:04:05+0900）
const stamp = (d) => d.toISOString().replace(/\.\d+Z$/, '+0000');

function put(home, path, body) {
  const p = join(home, path);
  mkdirSync(dirname(p), { recursive: true });
  writeFileSync(p, body);
}
const use = (id, name, input, days = 1) => JSON.stringify({ type: 'assistant', timestamp: ago(days).toISOString(), message: { content: [{ type: 'tool_use', id, name, input }] } });
const result = (id, content, extra = {}, days = 1) => JSON.stringify({ type: 'user', timestamp: ago(days).toISOString(), message: { content: [{ type: 'tool_result', tool_use_id: id, is_error: true, content }] }, ...extra });

function run(home, ...args) {
  const out = execFileSync(process.execPath, [SCRIPT, '--home', home, ...args], { encoding: 'utf8' });
  const lines = out.trim().split('\n');
  assert.equal(lines.length, 1, '出力はファイルのパス 1 行');
  return { path: lines[0], report: readFileSync(lines[0], 'utf8') };
}
const section = (report, head) => {
  const i = report.indexOf(head);
  assert.ok(i >= 0, `${head} が無い`);
  const rest = report.slice(i + head.length);
  const j = rest.search(/\n##/);
  return j < 0 ? rest : rest.slice(0, j);
};

test('回数・パスのまとめ・本文や引数を出さない・last の更新', () => {
  const home = mkdtempSync(join(tmpdir(), 'mreview-'));
  try {
    const log = [
      [ago(12), 'planner-edit', 'MITSUISHI-EDIT-001', 'Edit', 'C:\\Users\\someone\\proj\\.claude\\worktrees\\feature-a\\.gstack\\tmp\\autoplan\\gate.json'],
      [ago(2), 'planner-edit', 'MITSUISHI-EDIT-001', 'Edit', '/home/someone/other/.claude/worktrees/feature-b/.gstack/tmp/autoplan/gate.json'],
      [ago(2), 'planner-edit', 'MITSUISHI-EDIT-001', 'Write', '/home/someone/proj/CLAUDE-SECURITY-20260101-101010/.gitignore'],
      [ago(3), 'planner-edit', 'MITSUISHI-EDIT-001', 'Write', '/home/someone/proj/CLAUDE-SECURITY-20260202-111111/.gitignore'],
      [ago(2), 'bash', 'MITSUISHI-BASH-001', 'Bash', 'grep -rn "SECRET-ARG" src | head'],
      [ago(2), 'bash', 'MITSUISHI-BASH-001', 'Bash', 'PGPASSWORD=SECRET-ENV psql -c x; echo'],
      [ago(10), 'subagent', 'MITSUISHI-AGENT-002', 'Agent', 'executor model=fable'],
      [ago(40), 'skill-reminder', 'MITSUISHI-SKILL-001', 'Skill', 'gstack-upgrade'],
      [ago(1), 'planner-edit', 'MITSUISHI-FAIL-GIT', 'Edit', '/home/someone/x.ts（SECRET-ERR）'],
    ].map(([d, ...r]) => [stamp(d), ...r].join('\t'));
    put(home, '.claude/mitsuishi-dev/hooks.log', `${log.join('\n')}\n`);

    const session = [
      JSON.stringify({ type: 'user', timestamp: ago(1).toISOString(), message: { content: 'SECRET-BODY の tool_use の話' } }),
      use('a1', 'Edit', { file_path: '/x/SECRET-FILE.ts', new_string: 'SECRET-CONTENT' }),
      result('a1', 'PreToolUse:Edit hook error: [MITSUISHI-EDIT-001] SECRET-REASON', { toolDenialKind: 'permission-rule' }),
      use('a2', 'Edit', { file_path: '/x/y' }),
      use('a3', 'Bash', { command: 'curl SECRET-URL' }),
      use('a4', 'Edit', { file_path: '/x/y' }),
      use('a5', 'Edit', { file_path: '/x/y' }), // 4 回目は打ち直しに数えない
      result('a3', 'Permission for this action was denied by SECRET-CLASSIFIER', { toolDenialKind: 'automode-blocked' }),
      use('a6', 'Write', { file_path: '/x/z' }),
      result('a6', "The user doesn't want to proceed with this tool use. SECRET-NOTE", { toolDenialKind: 'user-rejected' }),
      use('a7', 'Read', { file_path: '/x/z' }),
      result('a7', 'SECRET-OUTPUT ふつうの失敗'),
      use('a8', 'Read', { file_path: '/x/z' }),
      result('a8', 'SECRET-CANCEL', { toolDenialKind: 'cancelled' }),
    ].join('\n');
    put(home, '.claude/projects/p1/s1.jsonl', `${session}\n{壊れた行 "tool_use"\n`);
    put(home, '.claude/projects/p2/s1.jsonl', `${session}\n`); // 写しは 2 度数えない
    put(home, '.claude/projects/p1/s1/subagents/agent-1.jsonl', [
      use('b1', 'Bash', { command: 'a && SECRET-ARG2' }),
      result('b1', '[MITSUISHI-BASH-001] x'),
    ].join('\n'));

    put(home, '.claude/projects/p1/memory/MEMORY.md', '- [確認の出るコマンドは打たない (14 回再発・SECRET-TITLE)](careful.md) — SECRET-HOOK\n');
    put(home, '.claude/projects/p1/memory/careful.md', 'SECRET-MEMO 12 回再発\n');
    put(home, '.claude/projects/p1/memory/japanese.md', 'SECRET-MEMO2（3回再発）\n');

    const { path, report } = run(home);
    assert.match(path.replace(/\\/g, '/'), /\.claude\/mitsuishi-dev\/review\/facts-\d{8}\.md$/);

    const hooks = section(report, '## フックの記録（hooks.log）');
    assert.match(hooks, /\| MITSUISHI-EDIT-001 \| 4 \| 1 \| 3 \|/);
    assert.match(hooks, /\| MITSUISHI-BASH-001 \| 2 \|/);
    assert.doesNotMatch(hooks, /SKILL-001/); // 期間の外

    const edit = section(report, '### MITSUISHI-EDIT-001 の対象');
    assert.match(edit, /\| <wt>\/\.gstack\/tmp\/…\/gate\.json \| 2 \|/);
    assert.match(edit, /\| <wt>\/CLAUDE-SECURITY-\*\/\.gitignore \| 2 \|/);
    const bash = section(report, '### MITSUISHI-BASH-001 の対象');
    assert.match(bash, /\| grep \| 1 \|/);
    assert.match(bash, /\| \(変数の代入\) \| 1 \|/);

    assert.match(section(report, '## 解決済みの候補'), /\| MITSUISHI-AGENT-002 \| 1 \|/);
    const never = section(report, '## 記録に一度も無いフック');
    assert.match(never, /MITSUISHI-AGENT-001 \| guard-subagent/);
    assert.match(never, /MITSUISHI-BASH-002 \| guard-bash/); // 識別子はフックの本文から拾う
    assert.doesNotMatch(never, /SKILL-001|EDIT-001/); // 期間の外でも記録があれば出さない

    const memo = section(report, '## メモの再発');
    assert.match(memo, /\| 確認の出るコマンドは打たない \| 14 \|/);
    assert.match(memo, /\| japanese \| 3 \|/);

    const stopped = section(report, '### フックに止められた回数');
    assert.match(stopped, /\| MITSUISHI-EDIT-001 \| 1 \| 2 \|/); // 直後の 3 回（Edit・Bash・Edit）のうち同じ道具は 2 回
    assert.match(stopped, /\| MITSUISHI-BASH-001 \| 1 \| 0 \|/);
    const refused = section(report, '### 許可を断られた呼び出し');
    assert.match(refused, /\| Bash（curl） \| 1 \|/);
    assert.match(refused, /\| Write \| 1 \|/);
    assert.doesNotMatch(refused, /Read|Edit/);

    assert.doesNotMatch(report, /SECRET|someone/);
    assert.equal(readFileSync(join(home, '.claude/mitsuishi-dev/review/last'), 'utf8'), `${ymd(new Date())}\n`);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});

test('記録が何も無くても作れる・--days で期間を変える', () => {
  const home = mkdtempSync(join(tmpdir(), 'mreview-'));
  try {
    const empty = run(home);
    assert.match(empty.report, /## メモの再発\n\nなし/);
    assert.ok(existsSync(join(home, '.claude/mitsuishi-dev/review/last')));
    put(home, '.claude/mitsuishi-dev/hooks.log', `${[stamp(ago(5)), 'bash', 'MITSUISHI-BASH-001', 'Bash', 'ls | wc'].join('\t')}\n`);
    assert.match(run(home, '--days', '7').report, /\| MITSUISHI-BASH-001 \| 1 \|/);
    assert.doesNotMatch(section(run(home, '--days', '3').report, '## フックの記録（hooks.log）'), /BASH-001/);
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});
