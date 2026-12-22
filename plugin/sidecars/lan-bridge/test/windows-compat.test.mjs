import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { zstdCompressSync } from 'node:zlib';
import { DeepSeekHarness } from '../src/deepseek.mjs';

test('DeepSeekHarness extracts Windows drive-letter image paths and ignores UNC paths', () => {
  const dir = makeTempDir();
  try {
    const sid = 'session-win11111-2222-3333-4444-555555555555';
    const sdir = join(dir, 'sessions', '--C-Users-demo-proj--', sid);
    mkdirSync(sdir, { recursive: true });
    const rows = [
      { type: 'session', version: 4, id: sid, createdAt: 1797821100000, cwd: 'C:\\Users\\demo\\proj', delegationDepth: 0 },
      {
        type: 'assistant/message',
        seq: 1,
        time: 1797821101000,
        data: {
          message: {
            role: 'assistant',
            content: [
              {
                type: 'text',
                text: '截图如下：![win](C:\\Users\\demo\\Downloads\\shot.png) 和 ![unc](//evil-host/share/x.png)',
              },
            ],
          },
        },
      },
    ];
    writeFileSync(
      join(sdir, 'session.v4.jsonl.zstd'),
      zstdCompressSync(Buffer.from(rows.map((r) => JSON.stringify(r)).join('\n') + '\n', 'utf8'))
    );

    const dsh = new DeepSeekHarness({ dshDir: dir, dshBin: null });
    dsh.scan();
    const id = 'dsh:' + sid;
    const summary = dsh.summaries.get(id);
    assert.equal(summary.projectPath, 'C:\\Users\\demo\\proj');
    const items = dsh.transcripts.get(id);
    assert.equal(items.length, 1);
    assert.equal(items[0].images?.length, 1);
    assert.equal(items[0].images[0].path, 'C:\\Users\\demo\\Downloads\\shot.png');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

function makeTempDir() {
  return mkdtempSync(join(tmpdir(), 'agy-win-compat-'));
}
