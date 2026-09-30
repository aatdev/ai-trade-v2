import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import {
  MAIN_DIALOG_SELECTOR,
  SUB_DIALOG_SELECTOR,
  MESSAGE_POPUP_SELECTOR,
} from '../src/core/alerts.js';

const ALERTS_SRC = readFileSync(fileURLToPath(new URL('../src/core/alerts.js', import.meta.url)), 'utf8');

// TradingView re-hashes CSS-module class names on each release
// (`.dialog-qyCw0PaN` → `.dialog-hsBoleDO` in Desktop 3.4), which silently broke
// alert creation. A hashed class is `<name>-<8 chars>` containing an uppercase
// letter or digit, used as `.cls` or `[class*="cls"]`.
const HASHED_CLASS = /(?:\.|class\*?=["'])[a-zA-Z]+-(?=[A-Za-z0-9_]*[A-Z0-9])[A-Za-z0-9_]{8}\b/g;

test('alert dialogs are located by stable data-qa-id attributes', () => {
  assert.equal(MAIN_DIALOG_SELECTOR, '[data-qa-id="alerts-create-edit-dialog"]');
  assert.equal(SUB_DIALOG_SELECTOR, '[data-qa-id="alerts-condition-add-edit-dialog"]');
  assert.equal(MESSAGE_POPUP_SELECTOR, '[data-qa-id="alerts-message-edit-dialog"]');
});

test('alerts.js uses no hashed CSS-module class selectors', () => {
  assert.deepEqual(ALERTS_SRC.match(HASHED_CLASS) || [], []);
});
