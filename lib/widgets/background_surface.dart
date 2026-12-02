import 'package:flutter/material.dart';

import 'surface_box.dart';

export 'surface_box.dart';

/// Gives each Material route its own opaque, textured background as it moves
/// over another one. The Scaffold still owns insets, ink and snackbars.
class AppScaffold extends StatelessWidget {
  final Color? backgroundColor;
  final bool? resizeToAvoidBottomInset;
  final PreferredSizeWidget? appBar;
  final Widget body;

  const AppScaffold({
    super.key,
    this.backgroundColor,
    this.resizeToAvoidBottomInset,
    this.appBar,
    required this.body,
  });

  @override
  Widget build(BuildContext context) => SurfaceBox(
    colour: backgroundColor,
    child: Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: resizeToAvoidBottomInset,
      appBar: appBar,
      body: body,
    ),
  );
}
