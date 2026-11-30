import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../logic/rider_rating.dart';

/// Rate the rider. The quick tags follow the stars (lib/features/ride/logic/
/// rider_rating.dart): praise for 4–5, "What could be better?" for 3, "What
/// went wrong?" for 1–2 — the same set the Ride completed screen offers.
class ReviewPage extends StatefulWidget {
  static const route = '/review';
  const ReviewPage({super.key});
  @override State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  int _stars = 0;
  final _comment = TextEditingController();
  final Set<String> _selected = {};

  @override
  void dispose() { _comment.dispose(); super.dispose(); }

  void _rate(int stars) => setState(() {
        _stars = stars;
        _selected.retainAll(keepTagsFor(stars, _selected));
      });

  @override
  Widget build(BuildContext context) {
    final ride = ModalRoute.of(context)?.settings.arguments as RideRequestModel?;
    final name = (ride?.userName ?? '').trim();
    final tags = riderRatingTags(_stars);
    final bad = _stars > 0 && _stars <= 2;
    final accent = bad ? AppColors.red : (AppColors.dark ? AppColors.primaryLight : AppColors.primary);
    return Scaffold(
      appBar: blueAppBar('Rate Rider'.tr, showBack: false),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(children: [
          const SizedBox(height: 16),
          CircleAvatar(radius: 42, backgroundColor: AppColors.cardBg,
            backgroundImage: (ride?.userProfilePicUrl ?? '').isNotEmpty ? NetworkImage(ride!.userProfilePicUrl) : null,
            child: (ride?.userProfilePicUrl ?? '').isNotEmpty
                ? null
                : Text(name.isNotEmpty ? name[0].toUpperCase() : 'U',
                    style: TextStyle(fontSize: 34, color: AppColors.textDark, fontWeight: FontWeight.w800))),
          const SizedBox(height: 12),
          Text(name.isNotEmpty ? name : 'Rider'.tr, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.textDark)),
          const SizedBox(height: 4),
          Text(ride?.pickupAddress ?? '', style: TextStyle(color: AppColors.textGrey, fontSize: 12), textAlign: TextAlign.center),
          const SizedBox(height: 32),
          Text('How was your rider?'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textDark)),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(5, (i) =>
            GestureDetector(
              key: ValueKey('review_star_${i + 1}'),
              onTap: () => _rate(i + 1),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(i < _stars ? Icons.star_rounded : Icons.star_border_rounded,
                  color: i < _stars ? const Color(0xFFFFB300) : AppColors.divider, size: 46),
              ),
            ),
          )),
          const SizedBox(height: 24),
          Text(riderRatingQuestion(_stars).tr,
              key: const ValueKey('rating_question'),
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: bad ? AppColors.red : AppColors.textDark)),
          const SizedBox(height: 12),
          // Quick tags: what they are depends on the stars.
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: tags.map((tag) {
            final sel = _selected.contains(tag);
            return FilterChip(
              key: ValueKey('rating_tag_$tag'),
              label: Text(tag.tr),
              selected: sel,
              onSelected: (v) => setState(() => v ? _selected.add(tag) : _selected.remove(tag)),
              backgroundColor: AppColors.cardBg,
              selectedColor: accent.withValues(alpha: 0.12),
              checkmarkColor: accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              labelStyle: TextStyle(color: sel ? accent : AppColors.textDark, fontWeight: FontWeight.w600),
              side: BorderSide(color: sel ? accent : Colors.transparent),
            );
          }).toList()),
          const SizedBox(height: 20),
          TextField(
            controller: _comment,
            maxLines: 3,
            decoration: InputDecoration(
              hintText: bad ? 'Tell us what happened (optional)'.tr : 'Add a comment (optional)'.tr,
            ),
          ),
          const SizedBox(height: 32),
          PrimaryButton(
            label: 'Submit Review'.tr,
            onTap: _stars == 0
                ? null
                : () async {
                    final review = riderReviewText(_stars, _selected, _comment.text);
                    if (ride != null && ride.id.isNotEmpty) {
                      try {
                        await DriverApiService.rateRide(ride.id, _stars, review);
                      } catch (_) {}
                    }
                    if (!context.mounted) return;
                    Navigator.pushNamedAndRemoveUntil(context, '/home', (_) => false);
                  },
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => Navigator.pushNamedAndRemoveUntil(context, '/home', (_) => false),
            child: Text('Skip'.tr, style: TextStyle(color: AppColors.textGrey)),
          ),
        ]),
      ),
    );
  }
}
