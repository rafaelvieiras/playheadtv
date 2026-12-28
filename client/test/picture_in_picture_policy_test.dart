import 'package:client/video/picture_in_picture_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('closing PiP pauses; back to tab keeps playing', () {
    expect(
      shouldPauseOnPictureInPictureLeave(
        requestedByApp: true,
        enteredWhileHidden: true,
        pageVisible: false,
      ),
      isFalse,
    );
    expect(
      shouldPauseOnPictureInPictureLeave(
        requestedByApp: false,
        enteredWhileHidden: true,
        pageVisible: true,
      ),
      isFalse,
      reason: 'returning to the tab keeps playback in the page',
    );
    expect(
      shouldPauseOnPictureInPictureLeave(
        requestedByApp: false,
        enteredWhileHidden: true,
        pageVisible: false,
      ),
      isTrue,
      reason: 'closing the background PiP pauses instead of playing audio',
    );
    expect(
      shouldPauseOnPictureInPictureLeave(
        requestedByApp: false,
        enteredWhileHidden: false,
        pageVisible: true,
      ),
      isTrue,
      reason: 'closing an explicit PiP window pauses',
    );
  });
}
