import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey, Uint8List;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'muse_files.dart';

Future<Uint8List?> videoThumbnail(String path) async {
  final player = Player(configuration: const PlayerConfiguration(muted: true));
  final video = VideoController(
    player,
    configuration: const VideoControllerConfiguration(
      width: 384,
      height: 256,
      enableHardwareAcceleration: false,
    ),
  );
  WidgetsBinding.instance.ensureVisualUpdate();
  try {
    await player.open(Media(path), play: false);
    await video.waitUntilFirstFrameRendered.timeout(const Duration(seconds: 4));
    final firstFrame = await player.screenshot();
    final duration = player.state.duration;
    if (duration <= const Duration(seconds: 2)) return firstFrame;
    await player.seek(
      Duration(milliseconds: (duration.inMilliseconds ~/ 10).clamp(0, 2000)),
    );
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return await player.screenshot() ?? firstFrame;
  } on TimeoutException {
    return await player.screenshot();
  } finally {
    await player.dispose();
  }
}

class MuseImageViewer extends StatefulWidget {
  const MuseImageViewer({super.key, required this.images, required this.start});

  final List<MuseItem> images;
  final int start;

  @override
  State<MuseImageViewer> createState() => _MuseImageViewerState();
}

class _MuseImageViewerState extends State<MuseImageViewer> {
  late int index = widget.start;

  void turn(int offset) {
    final next = index + offset;
    if (next >= 0 && next < widget.images.length) setState(() => index = next);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.images[index];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => turn(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => turn(1),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Center(
                child: Image.file(
                  File(item.path),
                  key: ValueKey(item.path),
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Text('画像を開けませんでした'),
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (offset, label) in [(-1, '前の画像'), (1, '次の画像')])
                    Expanded(
                      child: Semantics(
                        label: label,
                        button: true,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => turn(offset),
                        ),
                      ),
                    ),
                ],
              ),
              Positioned(
                top: 12,
                left: 12,
                child: IconButton.filledTonal(
                  tooltip: '一覧に戻る',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ),
              Positioned(
                bottom: 12,
                left: 64,
                right: 64,
                child: IgnorePointer(
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        child: Text(
                          '${index + 1} / ${widget.images.length}   ${item.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MusePlayback extends StatefulWidget {
  const MusePlayback({super.key, required this.item});

  final MuseItem item;

  @override
  State<MusePlayback> createState() => _MusePlaybackState();
}

class _MusePlaybackState extends State<MusePlayback> {
  late final Player player;
  VideoController? video;
  final subscriptions = <StreamSubscription<dynamic>>[];
  String? error;
  double? seek;

  @override
  void initState() {
    super.initState();
    player = Player();
    if (widget.item.kind == MuseKind.video) video = VideoController(player);
    subscriptions.add(player.stream.error.listen(showError));
    for (final stream in <Stream<dynamic>>[
      player.stream.position,
      player.stream.duration,
      player.stream.playing,
      player.stream.volume,
    ]) {
      subscriptions.add(
        stream.listen((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    unawaited(run(() => player.open(Media(widget.item.path))));
  }

  Future<void> run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      showError(e.toString());
    }
  }

  void showError(String message) {
    if (mounted) setState(() => error = message);
  }

  @override
  void dispose() {
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(player.dispose());
    super.dispose();
  }

  String time(Duration value) {
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final duration = player.state.duration;
    final max = duration.inMilliseconds.toDouble();
    final position = (seek ?? player.state.position.inMilliseconds.toDouble())
        .clamp(0.0, max);
    return Scaffold(
      appBar: AppBar(title: Text(widget.item.name)),
      body: Column(
        children: [
          Expanded(
            child: ColoredBox(
              color: Colors.black,
              child: Center(
                child: switch ((error, video)) {
                  (final message?, _) => Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '再生できませんでした。\n$message',
                      textAlign: TextAlign.center,
                    ),
                  ),
                  (_, final controller?) => Video(
                    controller: controller,
                    controls: NoVideoControls,
                  ),
                  _ => const Icon(
                    Icons.graphic_eq,
                    size: 112,
                    color: Color(0xffc77dea),
                  ),
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Row(
              children: [
                IconButton(
                  tooltip: player.state.playing ? '一時停止' : '再生',
                  icon: Icon(
                    player.state.playing ? Icons.pause : Icons.play_arrow,
                  ),
                  onPressed: error == null
                      ? () => run(player.playOrPause)
                      : null,
                ),
                Text(time(Duration(milliseconds: position.round()))),
                Expanded(
                  child: Slider(
                    label: '再生位置',
                    value: position,
                    max: max > 0 ? max : 1,
                    onChanged: max > 0 && error == null
                        ? (value) => setState(() => seek = value)
                        : null,
                    onChangeEnd: (value) async {
                      await run(
                        () =>
                            player.seek(Duration(milliseconds: value.round())),
                      );
                      if (mounted) setState(() => seek = null);
                    },
                  ),
                ),
                Text(time(duration)),
                if (video != null) ...[
                  const SizedBox(width: 16),
                  const Tooltip(
                    message: '音量',
                    child: Icon(Icons.volume_up_outlined),
                  ),
                  SizedBox(
                    width: 115,
                    child: Slider(
                      label: '音量',
                      max: 100,
                      value: player.state.volume.clamp(0, 100),
                      onChanged: error == null
                          ? (value) => run(() => player.setVolume(value))
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
