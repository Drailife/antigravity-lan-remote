import { execFile } from 'node:child_process';
import { statSync } from 'node:fs';
import { basename } from 'node:path';
import { promisify } from 'node:util';
import { BridgeError, invalid } from './auth.mjs';
import { isSensitiveFileName, resolveAllowedPath } from './files.mjs';

const execFileAsync = promisify(execFile);
const GIT_TIMEOUT_MS = 8000;
const MAX_LOG_LIMIT = 100;
const MAX_DIFF_CHARS = 120 * 1024;
const HASH_RE = /^[0-9a-fA-F]{4,40}$/;

async function runGit(cwd, args, { maxBuffer = 2 * 1024 * 1024 } = {}) {
  try {
    const { stdout } = await execFileAsync('git', ['-C', cwd, ...args], {
      timeout: GIT_TIMEOUT_MS,
      maxBuffer,
      windowsHide: true,
    });
    return stdout;
  } catch (err) {
    if (err?.code === 'ENOENT') {
      throw new BridgeError(503, 'GIT_UNAVAILABLE', '电脑端未找到 git 命令');
    }
    throw err;
  }
}

function parseRefs(rawRefs) {
  if (!rawRefs) return [];
  return rawRefs
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
}

function sanitizeDiff(rawDiff) {
  if (!rawDiff) return { diff: '', truncated: false };
  const chunks = rawDiff.split(/(?=^diff --git )/m);
  const kept = [];
  for (const chunk of chunks) {
    if (!chunk) continue;
    const firstLine = chunk.split(/\r?\n/, 1)[0] || '';
    const match = firstLine.match(/^diff --git a\/(.+?) b\/(.+)$/);
    if (match) {
      const fileA = basename(match[1]);
      const fileB = basename(match[2]);
      if (isSensitiveFileName(fileA) || isSensitiveFileName(fileB)) {
        kept.push(`diff --git a/${match[1]} b/${match[2]}\n[已隐藏敏感文件差异内容]\n`);
        continue;
      }
    }
    kept.push(chunk);
  }
  const joined = kept.join('');
  if (joined.length > MAX_DIFF_CHARS) {
    return { diff: joined.slice(0, MAX_DIFF_CHARS), truncated: true };
  }
  return { diff: joined, truncated: false };
}

export async function getGitLog(rawPath, { extraRoots = [], limit = 30, skip = 0 } = {}) {
  const realDir = resolveAllowedPath(rawPath, extraRoots);
  let st;
  try {
    st = statSync(realDir);
  } catch {
    throw new BridgeError(404, 'NOT_FOUND', 'Directory not found');
  }
  if (!st.isDirectory()) {
    throw invalid('Expected a directory path');
  }

  const safeLimit = Math.max(1, Math.min(MAX_LOG_LIMIT, Number.isSafeInteger(limit) ? limit : 30));
  const safeSkip = Math.max(0, Number.isSafeInteger(skip) ? skip : 0);

  let repoRoot;
  let branch = '';
  try {
    const out = await runGit(realDir, ['rev-parse', '--show-toplevel', '--abbrev-ref', 'HEAD']);
    const lines = out.trim().split(/\r?\n/);
    repoRoot = lines[0]?.trim() || realDir;
    branch = lines[1]?.trim() || '';
  } catch (err) {
    if (err instanceof BridgeError) throw err;
    return {
      isGitRepo: false,
      repoRoot: null,
      name: basename(realDir) || realDir,
      branch: null,
      dirtyCount: 0,
      commits: [],
      hasMore: false,
    };
  }

  if (branch === 'HEAD') {
    try {
      const shortHead = (await runGit(repoRoot, ['rev-parse', '--short', 'HEAD'])).trim();
      branch = shortHead ? `detached@${shortHead}` : 'HEAD';
    } catch {
      branch = 'HEAD';
    }
  }

  let dirtyCount = 0;
  try {
    const statusOut = await runGit(repoRoot, ['status', '--porcelain=v1', '--untracked-files=normal']);
    dirtyCount = statusOut
      .split(/\r?\n/)
      .filter((line) => line.length > 0).length;
  } catch {
    dirtyCount = 0;
  }

  let logOut = '';
  try {
    logOut = await runGit(repoRoot, [
      'log',
      `--skip=${safeSkip}`,
      '-n',
      String(safeLimit + 1),
      '--date=iso-strict',
      '--format=%H%x1f%h%x1f%an%x1f%aI%x1f%s%x1f%D%x1e',
    ]);
  } catch {
    // Empty repository with no commits yet
    return {
      isGitRepo: true,
      repoRoot,
      name: basename(repoRoot) || repoRoot,
      branch: branch || null,
      dirtyCount,
      commits: [],
      hasMore: false,
    };
  }

  const records = logOut
    .split('\x1e')
    .map((r) => r.trim())
    .filter(Boolean);

  const hasMore = records.length > safeLimit;
  const commits = records.slice(0, safeLimit).map((rec) => {
    const [hash = '', shortHash = '', author = '', date = '', subject = '', refsRaw = ''] = rec.split('\x1f');
    return {
      hash,
      shortHash,
      author,
      date,
      subject,
      refs: parseRefs(refsRaw),
    };
  });

  return {
    isGitRepo: true,
    repoRoot,
    name: basename(repoRoot) || repoRoot,
    branch: branch || null,
    dirtyCount,
    commits,
    hasMore,
  };
}

export async function getGitCommitDetail(rawPath, hash, { extraRoots = [] } = {}) {
  const realDir = resolveAllowedPath(rawPath, extraRoots);
  if (typeof hash !== 'string' || !HASH_RE.test(hash.trim())) {
    throw invalid('Invalid commit hash');
  }
  const cleanHash = hash.trim();

  let metaOut;
  try {
    metaOut = await runGit(realDir, [
      'show',
      '--no-color',
      '--numstat',
      '--format=%H%x1f%h%x1f%an%x1f%aI%x1f%s%x1f%b%x1e',
      cleanHash,
    ]);
  } catch (err) {
    if (err instanceof BridgeError) throw err;
    throw new BridgeError(404, 'NOT_FOUND', 'Commit not found');
  }

  const sepIdx = metaOut.indexOf('\x1e');
  const headerPart = sepIdx >= 0 ? metaOut.slice(0, sepIdx) : metaOut;
  const statPart = sepIdx >= 0 ? metaOut.slice(sepIdx + 1) : '';

  const [fullHash = cleanHash, shortHash = cleanHash.slice(0, 7), author = '', date = '', subject = '', bodyRaw = ''] =
    headerPart.split('\x1f');

  const files = [];
  let totalAdditions = 0;
  let totalDeletions = 0;
  for (const line of statPart.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const parts = trimmed.split('\t');
    if (parts.length < 3) continue;
    const [addRaw, delRaw, ...pathParts] = parts;
    const filePath = pathParts.join('\t');
    const binary = addRaw === '-' || delRaw === '-';
    const additions = binary ? 0 : Number.parseInt(addRaw, 10) || 0;
    const deletions = binary ? 0 : Number.parseInt(delRaw, 10) || 0;
    totalAdditions += additions;
    totalDeletions += deletions;
    files.push({ path: filePath, additions, deletions, binary });
  }

  let diffText = '';
  let diffTruncated = false;
  try {
    const rawDiff = await runGit(realDir, ['show', '--no-color', '--format=', '--unified=3', cleanHash], {
      maxBuffer: 4 * 1024 * 1024,
    });
    const sanitized = sanitizeDiff(rawDiff);
    diffText = sanitized.diff;
    diffTruncated = sanitized.truncated;
  } catch {
    diffText = '';
    diffTruncated = true;
  }

  return {
    hash: fullHash.trim(),
    shortHash: shortHash.trim(),
    author: author.trim(),
    date: date.trim(),
    subject: subject.trim(),
    body: bodyRaw.trim(),
    files,
    totalAdditions,
    totalDeletions,
    diff: diffText,
    diffTruncated,
  };
}
