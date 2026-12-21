import { randomUUID } from 'node:crypto';
import { BridgeError, invalid } from './auth.mjs';

export function validateQuestion({ question, options, allowFreeText = false, timeoutSec = 120 }) {
  if (
    typeof question !== 'string' ||
    !question.trim() ||
    !Array.isArray(options) ||
    !options.every((opt) => typeof opt === 'string' && opt.trim()) ||
    (!options.length && !allowFreeText) ||
    typeof allowFreeText !== 'boolean' ||
    !Number.isFinite(timeoutSec) ||
    timeoutSec <= 0 ||
    timeoutSec > 2147483
  )
    throw invalid('Provide a question, options and a valid timeout');
}

export class Questions {
  constructor({ emit }) {
    this.emit = emit;
    this.pending = new Map();
    this.recent = new Set();
  }
  list() {
    return Array.from(this.pending.values(), (v) => v.question);
  }
  request(input, mode, online, signal) {
    validateQuestion(input);
    const { question, options, conversationId = '', allowFreeText = false, timeoutSec = 120 } = input;
    if (mode === 'desk' || !online)
      return { status: 'deferred_to_mac', selectedOption: null, freeText: '' };
    const now = Date.now();
    const q = {
      id: 'qst_' + randomUUID(),
      question,
      options,
      conversationId,
      allowFreeText,
      status: 'pending',
      createdAt: new Date(now).toISOString(),
      expiresAt: new Date(now + timeoutSec * 1000).toISOString(),
    };
    return new Promise((finish) => {
      const cancel = () => this.resolve(q.id, 'deferred_to_mac');
      this.pending.set(q.id, {
        question: q,
        finish,
        timer: setTimeout(() => this.resolve(q.id, 'timeout'), timeoutSec * 1000),
        cleanup: () => signal?.removeEventListener('abort', cancel),
      });
      signal?.addEventListener('abort', cancel, { once: true });
      this.emit('question.requested', q);
      if (signal?.aborted) cancel();
    });
  }
  answer(id, { selectedOption = null, freeText = '' }) {
    const q = this.pending.get(id)?.question;
    if (q && Date.now() >= Date.parse(q.expiresAt)) this.resolve(id, 'timeout');
    if (this.recent.has(id))
      throw new BridgeError(409, 'QUESTION_ALREADY_ANSWERED', 'Question already resolved');
    if (!q) throw new BridgeError(404, 'QUESTION_NOT_FOUND', 'Unknown question');
    if (
      (selectedOption !== null && !q.options.includes(selectedOption)) ||
      typeof freeText !== 'string' ||
      (freeText && !q.allowFreeText) ||
      (selectedOption === null && !freeText.trim())
    )
      throw invalid('Invalid answer');
    return this.resolve(id, 'answered', selectedOption, freeText);
  }
  resolve(id, status, selectedOption = null, freeText = '') {
    const entry = this.pending.get(id);
    if (!entry) return;
    this.pending.delete(id);
    this.recent.add(id);
    if (this.recent.size > 1000) this.recent.delete(this.recent.values().next().value);
    clearTimeout(entry.timer);
    entry.cleanup();
    const result = { status, selectedOption, freeText };
    entry.finish(result);
    const question = { ...entry.question, ...result };
    this.emit('question.answered', question);
    return question;
  }
  deferAll() {
    for (const id of this.pending.keys()) this.resolve(id, 'deferred_to_mac');
  }
}
