import { openSync, readSync, closeSync, readdirSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, extname, isAbsolute, join, relative } from 'node:path';
import { BridgeError, invalid } from './auth.mjs';

export const MAX_TEXT_FILE_BYTES = 5 * 1024 * 1024; // Hard 5 MB cap for text files
export const MAX_IMAGE_FILE_BYTES = 10 * 1024 * 1024; // Hard 10 MB cap for image files

const IMAGE_EXTS = new Set(['.png', '.jpg', '.jpeg', '.webp', '.gif', '.heic']);

const SKIPPED_DIR_NAMES = new Set([
  '.git',
  '.DS_Store',
  'node_modules',
  'DerivedData',
  '.build',
  '.swiftpm',
  'Pods',
  '__pycache__',
  '.venv',
  'venv',
  '.next',
  '.cache',
]);

const BINARY_EXTS = new Set([
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.heic', '.bmp', '.tiff', '.ico', '.icns', '.psd',
  '.pdf', '.zip', '.tar', '.gz', '.tgz', '.bz2', '.xz', '.zstd', '.zst', '.7z', '.rar',
  '.mp4', '.mov', '.avi', '.mkv', '.webm', '.mp3', '.wav', '.m4a', '.flac', '.aac',
  '.exe', '.dll', '.dylib', '.so', '.a', '.o', '.obj', '.dmg', '.pkg', '.ipa', '.apk',
  '.jar', '.war', '.class', '.pyc', '.pyo', '.wasm', '.car', '.nib', '.storyboardc',
  '.sqlite', '.sqlite3', '.db', '.realm', '.tflite', '.onnx', '.mlmodel', '.mlpackage',
  '.pt', '.pth', '.ckpt', '.safetensors', '.bin', '.dat', '.ttf', '.otf', '.woff', '.woff2',
]);

const SENSITIVE_EXACT = new Set([
  '.credentials.yaml',
  'devices.json',
  'remote-proxy.json',
  'tls-identity.json',
  'auth.json',
  'id_rsa',
  'id_ed25519',
  'id_ecdsa',
  'id_dsa',
]);

const SENSITIVE_EXTS = new Set(['.pem', '.key', '.p12', '.pfx', '.mobileprovision', '.keystore', '.jks']);

export function isLocalAbsPath(p) {
  return (
    typeof p === 'string' &&
    ((p.startsWith('/') && !p.startsWith('//')) || /^[A-Za-z]:[\\/]/.test(p))
  );
}

export function isSensitiveFileName(name) {
  const lower = String(name || '').toLowerCase();
  if (SENSITIVE_EXACT.has(lower)) return true;
  if (lower === '.env' || (lower.startsWith('.env.') && !/\.(example|sample|template)$/.test(lower))) {
    return true;
  }
  const ext = extname(lower);
  if (SENSITIVE_EXTS.has(ext)) return true;
  return false;
}

export function isImageExtension(name) {
  return IMAGE_EXTS.has(extname(String(name || '').toLowerCase()));
}

export function isBinaryExtension(name) {
  return BINARY_EXTS.has(extname(String(name || '').toLowerCase()));
}

export function defaultAllowedProjectRoots(extraRoots = []) {
  const home = homedir();
  return [
    join(home, 'Documents'),
    join(home, 'Desktop'),
    join(home, 'Downloads'),
    join(home, 'Projects'),
    join(home, 'Code'),
    ...extraRoots.filter((r) => isLocalAbsPath(r)),
  ];
}

export function resolveAllowedPath(rawPath, extraRoots = []) {
  if (!isLocalAbsPath(rawPath)) {
    throw invalid('Invalid file path');
  }
  let real;
  try {
    real = realpathSync(rawPath);
  } catch {
    throw new BridgeError(404, 'NOT_FOUND', 'Path not found');
  }
  const roots = defaultAllowedProjectRoots(extraRoots);
  const allowed = roots.some((root) => {
    try {
      const realRoot = realpathSync(root);
      if (real === realRoot) return true;
      const rel = relative(realRoot, real);
      return Boolean(rel) && !rel.startsWith('..') && !isAbsolute(rel);
    } catch {
      return false;
    }
  });
  if (!allowed) {
    throw new BridgeError(403, 'FORBIDDEN_PATH', 'Path is outside permitted project folders');
  }
  return real;
}

function isWithinRoots(candidate, extraRoots = []) {
  try {
    resolveAllowedPath(candidate, extraRoots);
    return true;
  } catch {
    return false;
  }
}

export function listProjectDirectory(rawPath, { extraRoots = [], limit = 300 } = {}) {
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

  let dirEntries;
  try {
    dirEntries = readdirSync(realDir, { withFileTypes: true });
  } catch {
    throw new BridgeError(403, 'FORBIDDEN_PATH', 'Cannot read directory');
  }

  const entries = [];
  for (const dirent of dirEntries) {
    const name = dirent.name;
    if (SKIPPED_DIR_NAMES.has(name)) continue;
    if (isSensitiveFileName(name)) continue;
    const fullPath = join(realDir, name);
    let entryStat;
    try {
      entryStat = statSync(fullPath);
    } catch {
      continue;
    }
    const isDir = entryStat.isDirectory();
    if (!isDir && !entryStat.isFile()) continue;
    const size = isDir ? 0 : entryStat.size;
    const isImage = !isDir && isImageExtension(name);
    const isText = !isDir && !isBinaryExtension(name);
    const tooLarge = !isDir && (isImage ? size > MAX_IMAGE_FILE_BYTES : size > MAX_TEXT_FILE_BYTES);
    entries.push({
      name,
      path: fullPath,
      isDirectory: isDir,
      size,
      isText,
      isImage,
      tooLarge,
      modifiedAt: entryStat.mtime.toISOString(),
    });
  }

  entries.sort((a, b) => {
    if (a.isDirectory !== b.isDirectory) return a.isDirectory ? -1 : 1;
    return a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' });
  });

  const parent = dirname(realDir);
  const parentPath = parent !== realDir && isWithinRoots(parent, extraRoots) ? parent : null;
  const truncated = entries.length > limit;
  return {
    path: realDir,
    name: basename(realDir) || realDir,
    parentPath,
    maxFileBytes: MAX_TEXT_FILE_BYTES,
    maxImageBytes: MAX_IMAGE_FILE_BYTES,
    truncated,
    entries: entries.slice(0, limit),
  };
}

export function readProjectTextFile(rawPath, { extraRoots = [] } = {}) {
  const realFile = resolveAllowedPath(rawPath, extraRoots);
  const name = basename(realFile);
  if (isSensitiveFileName(name)) {
    throw new BridgeError(403, 'FORBIDDEN_PATH', 'Sensitive credential files cannot be viewed remotely');
  }
  if (isBinaryExtension(name)) {
    throw new BridgeError(415, 'UNSUPPORTED_FILE_TYPE', '仅支持查看文本/代码文件，不支持二进制文件');
  }
  let st;
  try {
    st = statSync(realFile);
  } catch {
    throw new BridgeError(404, 'NOT_FOUND', 'File not found');
  }
  if (!st.isFile()) {
    throw invalid('Expected a file path');
  }
  if (st.size > MAX_TEXT_FILE_BYTES) {
    const mb = (st.size / (1024 * 1024)).toFixed(2);
    throw new BridgeError(
      413,
      'FILE_TOO_LARGE',
      `文件大小 ${mb} MB，超过 5 MB 硬性限制，为节省流量不允许查看`
    );
  }

  // Bounded read up to MAX_TEXT_FILE_BYTES + 1 to defend against concurrent file growth
  const readCap = Math.min(st.size, MAX_TEXT_FILE_BYTES) + 1;
  const buf = Buffer.allocUnsafe(readCap);
  const fd = openSync(realFile, 'r');
  let totalRead = 0;
  try {
    while (totalRead < readCap) {
      const n = readSync(fd, buf, totalRead, readCap - totalRead, totalRead);
      if (n <= 0) break;
      totalRead += n;
    }
  } finally {
    closeSync(fd);
  }

  if (totalRead > MAX_TEXT_FILE_BYTES) {
    throw new BridgeError(
      413,
      'FILE_TOO_LARGE',
      '文件大小超过 5 MB 硬性限制，为节省流量不允许查看'
    );
  }

  const slice = buf.subarray(0, totalRead);
  // Check first 8 KB for NUL byte to reject disguised binary files
  const sniffLen = Math.min(slice.length, 8192);
  if (slice.subarray(0, sniffLen).includes(0x00)) {
    throw new BridgeError(415, 'UNSUPPORTED_FILE_TYPE', '检测到二进制内容，仅支持查看纯文本/代码文件');
  }

  const content = slice.toString('utf8');
  const lineCount = content.length === 0 ? 0 : content.split(/\r?\n/).length;
  return {
    path: realFile,
    name,
    size: totalRead,
    maxFileBytes: MAX_TEXT_FILE_BYTES,
    lineCount,
    language: extname(name).replace(/^\./, '').toLowerCase() || 'text',
    modifiedAt: st.mtime.toISOString(),
    content,
  };
}
