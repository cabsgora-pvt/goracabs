import 'hi_home.dart';
import 'hi_ride.dart';
import 'hi_account.dart';
import 'hi_reg.dart';
import 'hi_misc.dart';
import 'hi_go_home.dart';

/// Hindi for the driver app's English strings (see l10n.dart), keyed by the
/// exact English text; placeholders like {n} stay as they are. Split by area
/// so several people can add strings without clashing. A test checks that a
/// key present in two maps has the same Hindi in both.
final Map<String, String> hiStrings = {...hiCore, ...hiHome, ...hiRide, ...hiAccount, ...hiReg, ...hiMisc, ...hiGoHome};

/// Shared strings (language, theme, common words).
const Map<String, String> hiCore = {
  'Language': 'भाषा',
  'Choose your language': 'अपनी भाषा चुनें',
  'The app will show text in the language you pick.': 'आप जो भाषा चुनेंगे, ऐप उसी में दिखेगा।',
  'Language changed': 'भाषा बदल दी गई',
  'Continue': 'आगे बढ़ें',
  'Appearance': 'थीम',
  'Light': 'लाइट',
  'Dark': 'डार्क',
  'Same as phone': 'फ़ोन जैसा',
  'Cancel': 'रद्द करें',
  'OK': 'ठीक है',
  'Retry': 'फिर कोशिश करें',
  'Save': 'सेव करें',
  'Ride': 'राइड',
  'Rides': 'राइड्स',
  'Home': 'होम',
};
