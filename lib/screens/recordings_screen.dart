import 'package:flutter/material.dart';

import '../services/recording.dart';
import '../utils/dates.dart';
import '../widgets/background_surface.dart';
import '../widgets/gallery_video.dart';
import '../widgets/screen_header.dart';
import '../widgets/settings_panel.dart';
import 'send_recording.dart';

String recordingSize(SavedRecording recording) =>
    '${(recording.bytes / (1 << 20)).toStringAsFixed(1)} MB';

/// The folder lives in the app's private cache, outside the phone's gallery.
class RecordingsScreen extends StatefulWidget {
  const RecordingsScreen({super.key});

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    Recording.instance.look();
  }

  Future<void> _send(SavedRecording item) async {
    if (_sending) return;
    _sending = true;
    try {
      if (!await sendRecording(context, item) && mounted) {
        Recording.instance.look();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not send this recording')),
        );
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> _play(SavedRecording item) async {
    var send = false;
    await showGalleryVideo(
      context,
      video: () async => Uri.file(item.video),
      name: item.name,
      action: IconButton(
        tooltip: 'Send recording',
        color: Colors.white,
        icon: const Icon(Icons.send_rounded),
        onPressed: () {
          send = true;
          Navigator.of(context, rootNavigator: true).pop();
        },
      ),
    );
    if (send && mounted) await _send(item);
  }

  @override
  Widget build(BuildContext context) => AppScaffold(
    body: SafeArea(
      child: Column(
        children: [
          const ScreenHeader(title: 'Recordings', showBack: true),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: Recording.instance.kept,
              builder: (context, recordings, _) {
                if (recordings.isEmpty) {
                  return const Center(child: Text('No recordings yet'));
                }
                final h24 = MediaQuery.alwaysUse24HourFormatOf(context);
                return ListView.builder(
                  itemCount: recordings.length,
                  itemBuilder: (context, index) {
                    final item = recordings[index];
                    final time = item.modified;
                    return SettingsRow(
                      icon: Icons.play_circle_outline_rounded,
                      title:
                          '${Dates.day(time)} · ${Dates.time(time, h24: h24)}',
                      value: [
                        item.name,
                        recordingSize(item),
                        item.log == null ? 'Video only' : 'Video + log',
                      ].join(' · '),
                      onTap: () => _play(item),
                      trailing: IconButton(
                        tooltip: 'Send recording',
                        icon: const Icon(Icons.send_rounded),
                        onPressed: () => _send(item),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
