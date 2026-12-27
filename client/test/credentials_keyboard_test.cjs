// Unit test for the native sign-in keyboard guard in web/credentials_keyboard.js.
// Flutter web's capture-phase key handler calls preventDefault() for Backspace
// and arrow keys even while a platform-view input has focus; the guard must
// stop the event before that handler for form fields, while leaving Tab and
// Enter alone.
const assert = require('node:assert/strict');
const { install, isCredentialsField } = require('../web/credentials_keyboard.js');

function fakeWindow() {
  const listeners = {};
  return {
    addEventListener(type, fn, capture) {
      (listeners[type] ||= []).push({ fn, capture });
    },
    dispatch(type, target, key) {
      let stopped = 0;
      let prevented = 0;
      const event = {
        target,
        key,
        stopImmediatePropagation() { stopped++; },
        stopPropagation() { stopped++; },
        preventDefault() { prevented++; },
      };
      for (const entry of listeners[type] || []) entry.fn(event);
      return { stopped, prevented };
    },
    listeners,
  };
}

const inForm = { tagName: 'INPUT', closest: (sel) => sel === '#playheadtv-sign-in' ? {} : null };
const outside = { tagName: 'INPUT', closest: () => null };
const button = { tagName: 'BUTTON', closest: (sel) => sel === '#playheadtv-sign-in' ? {} : null };

assert.equal(isCredentialsField(inForm), true);
assert.equal(isCredentialsField(outside), false);
assert.equal(isCredentialsField(button), false);

const win = fakeWindow();
install(win);
assert.equal(win.listeners.keydown.length, 1);
assert.equal(win.listeners.keyup.length, 1);
assert.equal(win.listeners.keydown[0].capture, true);

for (const key of ['Backspace', 'ArrowLeft', 'ArrowRight', 'Delete', 'Home', 'End']) {
  assert.equal(win.dispatch('keydown', inForm, key).stopped, 1, `${key} in the form must be stopped`);
  assert.equal(win.dispatch('keydown', outside, key).stopped, 0, `${key} outside the form must not be stopped`);
}
for (const key of ['Tab', 'Enter']) {
  assert.equal(win.dispatch('keydown', inForm, key).stopped, 0, `${key} must stay on its existing path`);
}
assert.equal(win.dispatch('keyup', inForm, 'Backspace').stopped, 1);

console.log('credentials keyboard guard tests passed');
