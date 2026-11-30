import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/captain_ui/cap_tokens.dart';

/// A 4-digit code the driver types: the rider's OTP to start a ride, the
/// receiver's to hand over a parcel. Resolves to what was typed, or null on
/// Cancel.
///
/// Four boxes, no "e.g. 1234" hint: one real text field (numeric keypad,
/// digits only, paste) sits invisibly over the boxes, so a typed digit lands in
/// the next box by itself and a pasted "OTP: 4821" fills all four.
///
/// Holds no controller: the field keeps its own text and this keeps what was
/// typed. Both OTP dialogs used to create a controller and dispose it the
/// moment the dialog closed — while the field was still on screen animating
/// out — which failed with "A TextEditingController was used after being
/// disposed".
class OtpDialog extends StatefulWidget {
  final String title;
  /// Whose code it is, above the boxes: "OTP from rider".
  final String label;
  final String action;
  const OtpDialog({super.key, required this.title, required this.label, required this.action});

  static Future<String?> show(BuildContext context,
          {required String title, required String label, required String action}) =>
      showDialog<String>(
        context: context,
        builder: (_) => OtpDialog(title: title, label: label, action: action),
      );

  @override
  State<OtpDialog> createState() => _OtpDialogState();
}

/// Digits in a ride / parcel OTP. At this many the dialog submits itself.
const otpLength = 4;

/// The pause between the last digit and the automatic submit, so the driver
/// sees the full code before the dialog closes.
const otpAutoSubmitAfter = Duration(milliseconds: 250);

/// What goes in the boxes from whatever was typed or pasted: digits only, the
/// first [otpLength] of them ("OTP: 48 21" → "4821").
String otpDigitsOf(String v) {
  final d = v.replaceAll(RegExp(r'[^0-9]'), '');
  return d.length > otpLength ? d.substring(0, otpLength) : d;
}

class _OtpDialogState extends State<OtpDialog> {
  String _otp = '';
  bool _done = false;
  bool _focused = true;
  Timer? _auto;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() { if (mounted) setState(() => _focused = _focus.hasFocus); });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _submit() {
    if (_done) return;
    _done = true;
    _auto?.cancel();
    Navigator.pop(context, _otp);
  }

  void _changed(String v) {
    setState(() => _otp = otpDigitsOf(v));
    _auto?.cancel();
    if (_otp.length == otpLength) _auto = Timer(otpAutoSubmitAfter, () { if (mounted) _submit(); });
  }

  Widget _box(int i) {
    final digit = i < _otp.length ? _otp[i] : '';
    // The box the next digit goes in, while the keypad is up.
    final current = _focused && i == _otp.length.clamp(0, otpLength - 1) && _otp.length < otpLength;
    final filled = digit.isNotEmpty;
    return AnimatedContainer(
      key: ValueKey('otp_box_$i'),
      duration: const Duration(milliseconds: 120),
      width: 54, height: 60,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Cap.tile,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: current ? Cap.accent : (filled ? Cap.ink.withValues(alpha: 0.35) : Cap.divider),
          width: current ? 2 : 1.2,
        ),
      ),
      child: Text(digit, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: Cap.ink)),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Cap.surface,
    surfaceTintColor: Cap.surface,
    title: Text(widget.title, style: TextStyle(fontWeight: FontWeight.w800, color: Cap.ink)),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(widget.label, style: Cap.caption(size: 13)),
      const SizedBox(height: 12),
      // FittedBox: four 54pt boxes still fit a 320pt phone with large text.
      FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: 4 * 54 + 3 * 12,
          height: 60,
          child: Stack(children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              for (var i = 0; i < otpLength; i++) _box(i),
            ]),
            // The real field, over the boxes and invisible: taps focus it, a
            // long-press offers Paste. Its own text is never seen.
            Positioned.fill(
              child: Opacity(
                opacity: 0,
                child: TextField(
                  key: const ValueKey('otp_field'),
                  // The keypad is up the moment the dialog opens, digits only,
                  // and the code goes in by itself at the 4th digit.
                  autofocus: true,
                  focusNode: _focus,
                  onChanged: _changed,
                  onSubmitted: (_) => _submit(),
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  showCursor: false,
                  enableInteractiveSelection: true,
                  inputFormatters: [
                    // A paste keeps its digits only; then at most four.
                    TextInputFormatter.withFunction((old, v) {
                      final d = otpDigitsOf(v.text);
                      return TextEditingValue(text: d, selection: TextSelection.collapsed(offset: d.length));
                    }),
                  ],
                  decoration: const InputDecoration(border: InputBorder.none, counterText: ''),
                ),
              ),
            ),
          ]),
        ),
      ),
    ]),
    actions: [
      TextButton(
        onPressed: () { _done = true; _auto?.cancel(); Navigator.pop(context); },
        child: Text('Cancel'.tr, style: TextStyle(color: Cap.muted)),
      ),
      ElevatedButton(
        onPressed: _submit,
        style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white,
            minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 22)),
        child: Text(widget.action),
      ),
    ],
  );
}
