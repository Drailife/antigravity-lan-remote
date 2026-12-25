import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { getGitCommitDetail, getGitLog } from '../src/git.mjs';

function makeTempRepo() {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 'agy-git-test-')));
  const git = (args) =>
    execFileSync('git', ['-C', dir, ...args], {
      env: {
        ...process.env,
        GIT_AUTHOR_NAME: 'Test User',
        GIT_AUTHOR_EMAIL: 'test@example.com',
        GIT_COMMITTER_NAME: 'Test User',
        GIT_COMMITTER_EMAIL: 'test@example.com',
      },
      stdio: 'pipe',
    })
      .toString()
      .trim();

  git(['init', '-b', 'main']);
  writeFileSync(join(dir, 'hello.txt'), 'line1\nline2\n');
  git(['add', 'hello.txt']);
  git(['commit', '-m', 'feat: initial commit']);

  writeFileSync(join(dir, 'hello.txt'), 'line1\nline2-edited\nline3\n');
  writeFileSync(join(dir, '.env'), 'SECRET=topsecret\n');
  git(['add', 'hello.txt', '.env']);
  git(['commit', '-m', 'fix: update hello\n\nDetailed commit body here.']);

  writeFileSync(join(dir, 'untracked.txt'), 'dirty\n');
  return { dir, git };
}

test('getGitLog lists commits with branch, dirtyCount, and pagination', async () => {
  const { dir } = makeTempRepo();
  try {
    const page1 = await getGitLog(dir, { extraRoots: [dir], limit: 1, skip: 0 });
    assert.equal(page1.isGitRepo, true);
    assert.equal(page1.branch, 'main');
    assert.equal(page1.dirtyCount, 1);
    assert.equal(page1.commits.length, 1);
    assert.equal(page1.hasMore, true);
    assert.equal(page1.commits[0].subject, 'fix: update hello');
    assert.ok(page1.commits[0].shortHash.length >= 7);

    const page2 = await getGitLog(dir, { extraRoots: [dir], limit: 10, skip: 1 });
    assert.equal(page2.commits.length, 1);
    assert.equal(page2.hasMore, false);
    assert.equal(page2.commits[0].subject, 'feat: initial commit');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('getGitCommitDetail returns numstat, body, and redacts sensitive diff content', async () => {
  const { dir } = makeTempRepo();
  try {
    const log = await getGitLog(dir, { extraRoots: [dir], limit: 5 });
    const latestHash = log.commits[0].hash;
    const detail = await getGitCommitDetail(dir, latestHash, { extraRoots: [dir] });

    assert.equal(detail.hash, latestHash);
    assert.equal(detail.subject, 'fix: update hello');
    assert.equal(detail.body, 'Detailed commit body here.');
    assert.ok(detail.files.some((f) => f.path === 'hello.txt' && f.additions === 2 && f.deletions === 1));
    assert.match(detail.diff, /\+line2-edited/);
    assert.doesNotMatch(detail.diff, /topsecret/);
    assert.match(detail.diff, /已隐藏敏感文件差异内容/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('getGitLog gracefully reports non-git directory and rejects invalid paths/hashes', async () => {
  const plainDir = realpathSync(mkdtempSync(join(tmpdir(), 'agy-nongit-test-')));
  try {
    const res = await getGitLog(plainDir, { extraRoots: [plainDir] });
    assert.equal(res.isGitRepo, false);
    assert.deepEqual(res.commits, []);

    await assert.rejects(
      () => getGitLog(plainDir, { extraRoots: [] }),
      (err) => err?.code === 'FORBIDDEN_PATH'
    );
    await assert.rejects(
      () => getGitCommitDetail(plainDir, '--version', { extraRoots: [plainDir] }),
      (err) => err?.code === 'INVALID_REQUEST'
    );
  } finally {
    rmSync(plainDir, { recursive: true, force: true });
  }
});
