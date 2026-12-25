import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/attachments.dart';

/// One preview shared across the life of the sheet, even if its tile is recycled.
class GalleryCamera extends ValueNotifier<CameraController?> {
  GalleryCamera({this.requestPermission = true}) : super(null);

  // A system prompt on opening would take the keyboard from the composer.
  final bool requestPermission;
  bool _active = false;
  bool _asked = false;
  bool _closed = false;
  Future<void>? _changing;

  Future<void> show(bool active) {
    if (_active == active) return _changing ?? Future.value();
    _active = active;
    return _changing ??= _apply().whenComplete(() => _changing = null);
  }

  Future<void> _apply() async {
    bool active;
    do {
      active = _active;
      if (active) {
        await _open();
      } else {
        final camera = value;
        if (!_closed) value = null;
        await camera?.dispose();
      }
    } while (active != _active);
  }

  Future<void> _open() async {
    if (value != null) return;
    final request = requestPermission && !_asked;
    _asked = true;
    final allowed = await Attachments.instance.cameraAccess(request: request);
    if (!allowed || !_active) return;
    CameraController? camera;
    try {
      final cameras = await availableCameras();
      if (!_active || cameras.isEmpty) return;
      final rear = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      camera = CameraController(rear, ResolutionPreset.low, enableAudio: false);
      await camera.initialize();
      if (_active) {
        value = camera;
        camera = null;
      }
    } on CameraException {
      // Another app can be using the camera, or access may have changed.
    } finally {
      await camera?.dispose();
    }
  }

  @override
  void dispose() {
    unawaited(show(false));
    _closed = true;
    super.dispose();
  }
}

class GalleryCameraPreview extends StatelessWidget {
  final CameraController camera;

  const GalleryCameraPreview(this.camera, {super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: camera,
    builder: (context, value, _) {
      final size = value.previewSize!;
      final landscape = switch (value.deviceOrientation) {
        DeviceOrientation.landscapeLeft ||
        DeviceOrientation.landscapeRight => true,
        _ => false,
      };
      return FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: landscape ? size.width : size.height,
          height: landscape ? size.height : size.width,
          child: CameraPreview(camera),
        ),
      );
    },
  );
}
