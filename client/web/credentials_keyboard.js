// Stops Flutter web's global keyboard handler from consuming edits in the
// native HTML sign-in form. Flutter attaches a capture-phase keydown/keyup
// listener on window and calls preventDefault() for keys it dispatches to the
// Flutter focus tree (Backspace and arrow keys among them), even when focus is
// inside a platform-view <input>. Without this guard, typing into the password
// field works but Backspace and caret movement do nothing on mobile and desktop.
(function (root) {
  function isCredentialsField(target) {
    if (!target || target.tagName !== 'INPUT') return false;
    if (typeof target.closest !== 'function') return false;
    return Boolean(target.closest('#playheadtv-sign-in'));
  }

  function guard(event) {
    if (!isCredentialsField(event.target)) return;
    // Tab stays with the page navigation handler and Enter with the native
    // form submit; every other key belongs to the native input.
    if (event.key === 'Tab' || event.key === 'Enter') return;
    if (typeof event.stopImmediatePropagation === 'function') {
      event.stopImmediatePropagation();
    } else if (typeof event.stopPropagation === 'function') {
      event.stopPropagation();
    }
  }

  function install(win) {
    if (!win || typeof win.addEventListener !== 'function') return;
    win.addEventListener('keydown', guard, true);
    win.addEventListener('keyup', guard, true);
  }

  if (typeof window !== 'undefined' && window.addEventListener) install(window);

  if (typeof module !== 'undefined' && module.exports) {
    module.exports = { install, isCredentialsField };
  }
})(typeof window !== 'undefined' ? window : globalThis);
