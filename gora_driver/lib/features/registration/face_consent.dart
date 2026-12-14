import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/l10n.dart';
import '../../services/app_links.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_step_scaffold.dart';
import 'widgets/reg_ui.dart';

/// The driver's explicit consent to the face photo and face template (C6),
/// asked before the camera first opens for a face capture: at registration
/// (inline, as the face step) and before a stand-alone re-verification. The
/// face-signature / face-reverify calls then send `faceConsent: true`.
///
/// Kept on this phone for the signed-in driver (cleared at sign-out with the
/// rest of the session, Session.sessionKeys). Mid-ride face checks are not
/// held up by it: they run against a server deadline.
class FaceConsent {
  FaceConsent._();

  static const prefsKey = 'face_consent_at';

  static Future<bool> given() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getString(prefsKey) ?? '').isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static Future<void> record() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, DateTime.now().toUtc().toIso8601String());
    } catch (_) {}
  }

  /// The consent page first when it was not given on this phone. True when
  /// the driver has agreed (now or before).
  static Future<bool> ensure(BuildContext context) async {
    if (await given()) return true;
    if (!context.mounted) return false;
    final ok = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const FaceConsentPage()));
    return ok == true;
  }

  static const whatText =
      'A photo of your face, and a face template — numbers worked out from that photo on this phone that describe your face.';
  static const whyText =
      'To check that the person driving is the registered captain: now, and with occasional face checks during rides. '
      'The photo also becomes your profile photo, so riders can recognise you.';
  static const keepText =
      'Your face photo, face template and the photos from face checks are kept while your account is open, '
      'and deleted when your account is deleted. The template and face-check photos are seen only by Gora\'s team, never by riders.';
  static const agreeText =
      'I agree that Gora may capture and use my face photo and face template as described above.';
}

/// What is captured, why, how long it is kept, a checkbox and "Agree and
/// continue" — disabled until the box is ticked.
class FaceConsentBody extends StatefulWidget {
  /// Called once the box is ticked and the button pressed (after the consent
  /// is recorded).
  final VoidCallback onAgreed;
  /// Registration look (step scaffold) or a plain page.
  final bool registration;
  const FaceConsentBody({super.key, required this.onAgreed, this.registration = true});

  @override
  State<FaceConsentBody> createState() => _FaceConsentBodyState();
}

class _FaceConsentBodyState extends State<FaceConsentBody> {
  bool _ticked = false;
  bool _saving = false;

  Future<void> _agree() async {
    if (!_ticked || _saving) return;
    setState(() => _saving = true);
    await FaceConsent.record();
    if (!mounted) return;
    setState(() => _saving = false);
    widget.onAgreed();
  }

  Widget _point(IconData icon, Color color, String title, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          RegIconBadge(icon: icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title.tr, style: Cap.body(size: 15, weight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(text.tr, style: Cap.caption(size: 13, color: Cap.ink).copyWith(height: 1.4)),
            ]),
          ),
        ]),
      );

  List<Widget> get _content => [
        RegSectionCard(
          icon: Icons.face_retouching_natural_rounded,
          color: RegPalette.blue,
          title: 'Your face photo'.tr,
          children: [
            _point(Icons.photo_camera_front_rounded, RegPalette.blue, 'What we capture', FaceConsent.whatText),
            _point(Icons.verified_user_rounded, RegPalette.green, 'Why', FaceConsent.whyText),
            _point(Icons.schedule_rounded, RegPalette.orange, 'How long we keep it', FaceConsent.keepText),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('face_consent_privacy'),
                onPressed: () => AppLinks.openPrivacy(context),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: Text('Privacy Policy'.tr),
              ),
            ),
          ],
        ),
        Material(
          color: Colors.transparent,
          child: CheckboxListTile(
            key: const ValueKey('face_consent_check'),
            value: _ticked,
            onChanged: _saving ? null : (v) => setState(() => _ticked = v == true),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: Text(FaceConsent.agreeText.tr, style: Cap.body(size: 14, weight: FontWeight.w600)),
          ),
        ),
      ];

  Widget get _cta => RegCta(
        key: const ValueKey('face_consent_agree'),
        label: 'Agree and continue'.tr,
        loading: _saving,
        dimmed: !_ticked,
        onPressed: _ticked ? _agree : null,
      );

  @override
  Widget build(BuildContext context) {
    if (widget.registration) {
      return RegStepScaffold(
        step: CapRegSteps.face,
        stepLabel: 'Face verification'.tr,
        title: 'Before your face photo'.tr,
        subtitle: 'Please read this before the camera opens.'.tr,
        bottom: _cta,
        children: _content,
      );
    }
    return Column(children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 8), children: [
          Text('Please read this before the camera opens.'.tr, style: Cap.caption(size: 13.5, color: Cap.ink)),
          const SizedBox(height: 12),
          ..._content,
        ]),
      ),
      RegBottomBar(child: _cta),
    ]);
  }
}

/// The consent as its own page (before a stand-alone re-verification); pops
/// true once agreed.
class FaceConsentPage extends StatelessWidget {
  const FaceConsentPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Cap.bg,
        appBar: AppBar(title: Text('Before your face photo'.tr)),
        body: FaceConsentBody(registration: false, onAgreed: () => Navigator.pop(context, true)),
      );
}
