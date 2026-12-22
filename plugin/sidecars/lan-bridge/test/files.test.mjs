import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import {
  MAX_IMAGE_FILE_BYTES,
  MAX_TEXT_FILE_BYTES,
  listProjectDirectory,
  readProjectTextFile,
} from '../src/files.mjs';

function makeTempProject() {
  return mkdtempSync(join(tmpdir(), 'agy-files-test-'));
}

test('listProjectDirectory lists folders first, filters secrets/node_modules, and flags >5MB files', () => {
  const root = makeTempProject();
  try {
    mkdirSync(join(root, 'src'));
    mkdirSync(join(root, 'node_modules'));
    writeFileSync(join(root, 'README.md'), '# hello\nworld\n');
    writeFileSync(join(root, '.env'), 'SECRET=123\n');
    writeFileSync(join(root, '.env.example'), 'SECRET=\n');
    writeFileSync(join(root, 'photo.png'), Buffer.from([0x89, 0x50, 0x4e, 0x47]));
    writeFileSync(join(root, 'huge.png'), Buffer.alloc(MAX_IMAGE_FILE_BYTES + 1, 0x00));
    writeFileSync(join(root, 'huge.log'), Buffer.alloc(MAX_TEXT_FILE_BYTES + 10, 0x61));

    const res = listProjectDirectory(root, { extraRoots: [root] });
    const names = res.entries.map((e) => e.name);
    assert.ok(names.includes('src'));
    assert.ok(!names.includes('node_modules'));
    assert.ok(!names.includes('.env'));
    assert.ok(names.includes('.env.example'));
    assert.equal(res.entries[0].name, 'src');
    assert.equal(res.entries[0].isDirectory, true);

    const huge = res.entries.find((e) => e.name === 'huge.log');
    assert.equal(huge.tooLarge, true);
    const png = res.entries.find((e) => e.name === 'photo.png');
    assert.equal(png.isText, false);
    assert.equal(png.isImage, true);
    assert.equal(png.tooLarge, false);
    const hugePng = res.entries.find((e) => e.name === 'huge.png');
    assert.equal(hugePng.isImage, true);
    assert.equal(hugePng.tooLarge, true);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('readProjectTextFile reads <=5MB text files and strictly rejects >5MB, binary, and secret files', () => {
  const root = makeTempProject();
  try {
    const okPath = join(root, 'app.swift');
    writeFileSync(okPath, 'import SwiftUI\nstruct Demo {}\n');
    const ok = readProjectTextFile(okPath, { extraRoots: [root] });
    assert.equal(ok.name, 'app.swift');
    assert.equal(ok.language, 'swift');
    assert.equal(ok.lineCount, 3);
    assert.match(ok.content, /struct Demo/);

    // Hard 5 MB limit: exact 5 MB allowed, 5 MB + 1 byte rejected with 413
    const exact5MB = join(root, 'exact5mb.txt');
    writeFileSync(exact5MB, Buffer.alloc(MAX_TEXT_FILE_BYTES, 0x61));
    const exactRes = readProjectTextFile(exact5MB, { extraRoots: [root] });
    assert.equal(exactRes.size, MAX_TEXT_FILE_BYTES);

    const over5MB = join(root, 'over5mb.txt');
    writeFileSync(over5MB, Buffer.alloc(MAX_TEXT_FILE_BYTES + 1, 0x61));
    assert.throws(
      () => readProjectTextFile(over5MB, { extraRoots: [root] }),
      (err) => err.status === 413 && err.code === 'FILE_TOO_LARGE'
    );

    // Binary content disguised with .txt extension rejected with 415
    const disguised = join(root, 'fake.txt');
    writeFileSync(disguised, Buffer.from([0x68, 0x69, 0x00, 0x01, 0x02]));
    assert.throws(
      () => readProjectTextFile(disguised, { extraRoots: [root] }),
      (err) => err.status === 415 && err.code === 'UNSUPPORTED_FILE_TYPE'
    );

    // Secret file rejected with 403
    const envPath = join(root, '.env');
    writeFileSync(envPath, 'TOKEN=secret\n');
    assert.throws(
      () => readProjectTextFile(envPath, { extraRoots: [root] }),
      (err) => err.status === 403 && err.code === 'FORBIDDEN_PATH'
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
