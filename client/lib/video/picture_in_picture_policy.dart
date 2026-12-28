// When leaving the browser's Picture-in-Picture window should pause the
// channel. Closing the PiP window pauses; using its "back to tab" button keeps
// playing in the page. Chrome exposes no reason on the leave event, so the
// decision uses what the browser does report: whether the app asked to exit,
// whether PiP was entered while the tab was hidden (automatic PiP), and whether
// the page is visible when the leave arrives.
bool shouldPauseOnPictureInPictureLeave({
  required bool requestedByApp,
  required bool enteredWhileHidden,
  required bool pageVisible,
}) {
  if (requestedByApp) return false;
  if (!enteredWhileHidden) return true;
  return !pageVisible;
}
