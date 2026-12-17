import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';

// Batch D16: "how to use the app" videos the admin adds (Drivers → Training
// Videos). A tap opens the video in the YouTube app (or the browser).
class TrainingVideosPage extends StatefulWidget {
  static const route = '/training-videos';
  const TrainingVideosPage({super.key});

  /// Opens a video link; true when something opened. Tests replace it.
  static Future<bool> Function(Uri uri) open =
      (u) => launchUrl(u, mode: LaunchMode.externalApplication);

  @override
  State<TrainingVideosPage> createState() => _TrainingVideosPageState();
}

class _TrainingVideosPageState extends State<TrainingVideosPage> {
  List<Map<String, dynamic>>? _videos;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _failed = false; });
    try {
      final res = await DriverApiService.getTrainingVideos();
      if (!mounted) return;
      if (res['_status'] != null || res['videos'] is! List) {
        setState(() { _loading = false; _failed = true; });
        return;
      }
      setState(() {
        _videos = (res['videos'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e))
            .where((v) => (v['url'] ?? '').toString().startsWith('https://')).toList();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _failed = true; });
    }
  }

  Future<void> _play(Map<String, dynamic> v) async {
    final uri = Uri.tryParse((v['url'] ?? '').toString());
    var ok = false;
    if (uri != null) {
      try { ok = await TrainingVideosPage.open(uri); } catch (_) {}
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(
        key: const ValueKey('training_open_failed'),
        content: Text('Could not open the video'.tr),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Training videos'.tr),
      backgroundColor: AppColors.cardBg,
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_failed) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('Could not load the videos'.tr, style: TextStyle(color: AppColors.textGrey)),
        const SizedBox(height: 10),
        OutlinedButton(key: const ValueKey('training_retry'), onPressed: _load, child: Text('Retry'.tr)),
      ]));
    }
    final list = _videos ?? const [];
    if (list.isEmpty) {
      return Center(child: Padding(
        key: const ValueKey('training_empty'),
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text('No training videos yet. Check again later.'.tr,
            textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey)),
      ));
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: list.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (_, i) {
          if (i == 0) {
            return Text('Learn how to use Gora Captain — tap a video to watch.'.tr,
                style: TextStyle(color: AppColors.textGrey, fontSize: 13));
          }
          return _card(list[i - 1], i);
        },
      ),
    );
  }

  Widget _card(Map<String, dynamic> v, int n) {
    final thumb = (v['thumbnail'] ?? '').toString();
    final desc = (v['description'] ?? '').toString();
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('training_video_${v['id']}'),
        onTap: () => _play(v),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              Container(
                color: AppColors.primaryDark,
                child: thumb.startsWith('https://')
                    ? Image.network(thumb, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink())
                    : null,
              ),
              Center(child: Container(
                width: 60, height: 60,
                decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 40),
              )),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('$n. ${v['title'] ?? ''}',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textDark)),
              if (desc.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(desc, style: TextStyle(fontSize: 13, color: AppColors.textGrey)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}
