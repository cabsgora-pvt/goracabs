import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../utils/driver_rating.dart';
import '../utils/rating_prompt.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'home_screen.dart';

class RatingScreen extends StatefulWidget {
  final String driverName;
  final String vehicleName;
  final int? selectedTip;
  final String? rideId;
  /// Driver's photo for the header avatar; the initial is shown without one.
  final String driverPhotoUrl;
  /// How the ride was paid, from the server's settlement ("Paid ₹240 from your
  /// Gora wallet", "Please pay ₹240 in cash to your driver"), or null.
  final String? paymentNote;

  const RatingScreen({
    super.key,
    required this.driverName,
    required this.vehicleName,
    this.selectedTip,
    this.rideId,
    this.driverPhotoUrl = '',
    this.paymentNote,
  });

  @override
  State<RatingScreen> createState() => _RatingScreenState();
}

class _RatingScreenState extends State<RatingScreen> {
  int selectedRating = 0;
  final _feedbackController = TextEditingController();
  // Quick suggestions picked under the stars (English, see driver_rating.dart).
  Set<String> _tags = {};

  void _rate(int stars) => setState(() {
        selectedRating = stars;
        // Only what the new stars offer stays picked.
        _tags = keepDriverTagsFor(stars, _tags);
      });

  void _toggleTag(String tag) => setState(() {
        _tags = {..._tags};
        if (!_tags.remove(tag)) _tags.add(tag);
      });

  @override
  void initState() {
    super.initState();
    // Home asks once about a trip that ended while the app was closed; a
    // rating screen seen here (from the ride screen or from home) settles it.
    final id = widget.rideId;
    if (id != null) RatingPrompts.mark(id);
  }

  @override
  void dispose() {
    _feedbackController.dispose();
    super.dispose();
  }

  static const _labels = ['', 'Terrible', 'Bad', 'Okay', 'Good', 'Excellent'];

  // The rating is on its way: Submit is off, so a second tap cannot send it
  // twice.
  bool _submitting = false;

  Future<void> _submit() async {
    if (_submitting || selectedRating == 0) return;
    String? notice;
    if (widget.rideId != null) {
      setState(() => _submitting = true);
      Map<String, dynamic> res;
      try {
        res = await ApiService.rateRide(
          widget.rideId!,
          selectedRating,
          _feedbackController.text.trim(),
          tags: driverRatingTagsToSend(selectedRating, _tags),
        );
      } catch (_) {
        res = {'offline': true};
      }
      if (!mounted) return;
      // A ride can be rated once, and only once it is complete. Neither is
      // worth stopping the rider for; say so and carry on home.
      final code = (res['code'] ?? '').toString();
      if (code == 'ALREADY_RATED') {
        notice = 'You have already rated this trip.'.tr;
      } else if (code == 'NOT_COMPLETED') {
        notice = 'This trip can be rated once it is complete.'.tr;
      } else if (res['offline'] == true || res['error'] != null) {
        // It used to go home as if sent, and the rating was lost. The rider
        // stays, with what they wrote, and can send it again (or skip).
        setState(() => _submitting = false);
        final msg = res['offline'] == true
            ? ApiService.offlineMessage.tr
            : 'Could not send your rating: {error}'.trf({'error': res['error'].toString().tr});
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            key: const ValueKey('rating-failed'),
            content: Text(msg),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 8),
            persist: false,
            action: SnackBarAction(label: 'Retry'.tr, textColor: Colors.white, onPressed: _submit),
          ));
        return;
      }
    }
    if (!mounted) return;
    if (notice != null) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(notice)));
    _goHome();
  }

  void _goHome() {
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (context) => const HomeScreen()),
      (route) => false,
    );
  }

  /// One quick suggestion: a pill that fills with the brand colour when picked.
  Widget _tagChip(String tag) {
    final on = _tags.contains(tag);
    final accent = RideUi.accent(context);
    return Material(
      color: on ? accent.withValues(alpha: 0.14) : RideUi.tile(context),
      shape: StadiumBorder(side: BorderSide(color: on ? accent : RideUi.divider(context), width: on ? 1.5 : 1)),
      child: InkWell(
        key: ValueKey('rating-tag-$tag'),
        customBorder: const StadiumBorder(),
        onTap: () => _toggleTag(tag),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (on) ...[
              Icon(Icons.check_rounded, size: 16, color: accent),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(tag.tr,
                  style: RideUi.body(context, size: 13, weight: on ? FontWeight.w700 : FontWeight.w600)
                      .copyWith(color: on ? accent : RideUi.ink(context))),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(color: Colors.green.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.check_circle_rounded, color: Colors.green, size: 16),
                        const SizedBox(width: 6),
                        Text('Trip completed'.tr, style: const TextStyle(color: Colors.green, fontWeight: FontWeight.w800, fontSize: 12.5)),
                      ]),
                    ),
                    if ((widget.paymentNote ?? '').isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Container(
                        key: const ValueKey('payment-note'),
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(12)),
                        child: Row(children: [
                          Icon(Icons.payments_outlined, size: 20, color: RideUi.ink(context)),
                          const SizedBox(width: 10),
                          Expanded(child: Text(widget.paymentNote!,
                              style: RideUi.body(context, size: 13.5, weight: FontWeight.w700))),
                        ]),
                      ),
                    ],
                    const SizedBox(height: 24),
                    DriverAvatar(name: widget.driverName, photoUrl: widget.driverPhotoUrl, radius: 46),
                    const SizedBox(height: 18),
                    Text(
                      'How was your ride with {name}?'.trf({'name': widget.driverName}),
                      textAlign: TextAlign.center,
                      style: RideUi.title(context, size: 22),
                    ),
                    if (widget.vehicleName.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(widget.vehicleName, style: RideUi.caption(context, size: 13.5)),
                    ],
                    const SizedBox(height: 26),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(5, (index) {
                          return IconButton(
                            key: ValueKey('rating-star-${index + 1}'),
                            onPressed: () => _rate(index + 1),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            constraints: const BoxConstraints(),
                            icon: Icon(
                              index < selectedRating ? Icons.star_rounded : Icons.star_outline_rounded,
                              color: index < selectedRating ? const Color(0xFFFFB300) : RideUi.muted(context),
                              size: 50,
                            ),
                          );
                        }),
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 20,
                      child: Text(_labels[selectedRating].tr, style: RideUi.body(context, size: 14, weight: FontWeight.w700)),
                    ),
                    if (driverRatingQuestion(selectedRating) case final question?) ...[
                      const SizedBox(height: 18),
                      Text(question.tr,
                          key: const ValueKey('rating-question'),
                          textAlign: TextAlign.center,
                          style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
                      const SizedBox(height: 12),
                      Wrap(
                        key: const ValueKey('rating-tags'),
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [for (final t in driverRatingTags(selectedRating)) _tagChip(t)],
                      ),
                    ],
                    const SizedBox(height: 22),
                    TextField(
                      key: const ValueKey('rating-comment'),
                      controller: _feedbackController,
                      maxLines: 4,
                      maxLength: 500,
                      decoration: InputDecoration(
                        hintText: 'Write your feedback about the driver and ride...'.tr,
                        hintStyle: RideUi.caption(context, size: 14),
                        filled: true,
                        fillColor: RideUi.tile(context),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: RideUi.accent(context), width: 1.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                PrimaryRideButton(
                  key: const ValueKey('rating-submit'),
                  label: _submitting ? 'Sending…'.tr : 'Submit Rating'.tr,
                  onPressed: selectedRating == 0 || _submitting ? null : _submit,
                ),
                // Always there (it used to appear only after a failed send):
                // rating is never a toll on the next booking. Home asks about
                // a ride once (RatingPrompts.mark, when this screen opened),
                // so skipping does not bring it back.
                if (!_submitting)
                  TextButton(
                    key: const ValueKey('rating-skip'),
                    onPressed: _goHome,
                    child: Text('Skip for now'.tr),
                  ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}
