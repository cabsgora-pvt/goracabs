import 'package:flutter/services.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Indian mobile numbers typed or PASTED into a phone field.
//
// The fields used to filter to digits and then cut at 10 characters, so a
// copied "+91 98765 43210" became "9198765432" — the country code kept, the
// last two digits lost. A paste is now normalised the way a person reads it:
// non-digits dropped, a leading 91 / 0 (country code, trunk zero, 0091…)
// dropped when there are more than 10 digits, and the LAST 10 digits kept.
// ─────────────────────────────────────────────────────────────────────────────

/// The 10-digit Indian mobile number in [input]: non-digits removed; with more
/// than [max] digits a leading `0`s / `91` (+91, 0091, 091, 0…) is dropped,
/// then the last [max] digits are kept. Fewer digits come back as they are.
///
/// "+91 98765 43210", "919876543210", "+919876543210", "098765 43210" →
/// "9876543210".
String normalizeIndianPhone(String input, {int max = 10}) {
  var d = input.replaceAll(RegExp(r'\D'), '');
  if (d.length <= max) return d;
  // 0091… / 0… → 91… / …
  while (d.length > max && d.startsWith('0')) {
    d = d.substring(1);
  }
  if (d.length > max && d.startsWith('91')) d = d.substring(2);
  // +91 0… (country code and trunk zero both pasted)
  while (d.length > max && d.startsWith('0')) {
    d = d.substring(1);
  }
  return d.length > max ? d.substring(d.length - max) : d;
}

/// A phone field's formatter: digits only, at most [max] of them.
///
/// Typing works as before — a key pressed in a full field is ignored (the
/// number is not shifted). A paste, an autofill or any edit that adds more
/// than one digit at once is normalised with [normalizeIndianPhone], so a
/// copied "+91 98765 43210" lands as "9876543210".
class IndianPhoneInputFormatter extends TextInputFormatter {
  final int max;
  const IndianPhoneInputFormatter({this.max = 10});

  static final _nonDigit = RegExp(r'\D');

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = newValue.text;
    final digits = text.replaceAll(_nonDigit, '');
    // Plain typing / deleting within the limit: untouched.
    if (digits == text && digits.length <= max) return newValue;
    if (digits.length <= max) {
      // Non-digits typed or pasted (spaces, '-', '+'): dropped, the cursor
      // stays after the same digits.
      final at = newValue.selection.baseOffset.clamp(0, text.length);
      final cursor = text.substring(0, at).replaceAll(_nonDigit, '').length;
      return TextEditingValue(text: digits, selection: TextSelection.collapsed(offset: cursor));
    }
    final before = oldValue.text.replaceAll(_nonDigit, '').length;
    // One more key in a full field: ignored, as the length limit did.
    if (digits.length == before + 1 && before >= max) return oldValue;
    final out = normalizeIndianPhone(digits, max: max);
    return TextEditingValue(text: out, selection: TextSelection.collapsed(offset: out.length));
  }
}
