// Page routes for in-app navigation. A MaterialPageRoute animates its
// transitions on Android, which on a TV box repaints a full screen just to
// cross a divider between the mosaic, Settings and the player. The destination
// settles to the same pixels; only the transition frames are removed.
import 'package:flutter/material.dart';

Route<T> playheadRoute<T>({
  required WidgetBuilder builder,
  RouteSettings? settings,
}) =>
    PageRouteBuilder<T>(
      pageBuilder: (context, animation, secondaryAnimation) => builder(context),
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      settings: settings,
    );
