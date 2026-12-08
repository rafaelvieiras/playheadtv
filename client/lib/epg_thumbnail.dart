// The "Live picture in the guide" choice, shared by the player (which decides whether the
// picture is in the scene at all while the guide is open) and the guide (which leaves the
// matching hole). Static on purpose, like `Dimmer.level`: there is one player per process,
// and the choice cannot change while the guide is open (Settings is another screen).
//
// Off (the default): the picture leaves the scene for as long as the guide is up, and the
// guide draws an opaque layer where it was. The resource is the reason. A texture that is
// drawn makes the whole guide rasterize again for every frame the stream produces, and on a
// television box that was one core of CPU to show a corner nobody looks at. The stream is
// never touched: it keeps playing, and it is back on the first frame after the guide closes.
//
// On: the video shrinks into the corner of the details panel and the guide cuts the matching
// hole, which is the older behaviour — pretty, and paid for.
import 'package:flutter/foundation.dart';

class EpgThumbnailSetting {
  static final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
}
