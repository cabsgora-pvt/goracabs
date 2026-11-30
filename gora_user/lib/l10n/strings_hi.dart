import 'hi_ride.dart';
import 'hi_account.dart';
import 'hi_home.dart';

/// Hindi for the app's English strings (see l10n.dart), keyed by the exact
/// English text; placeholders like {n} stay as they are. Split by area so
/// several people can add strings without clashing; a later map wins.
final Map<String, String> hiStrings = {...hiCore, ...hiRide, ...hiAccount, ...hiHome};

/// Shared strings (language, theme, driver details).
const Map<String, String> hiCore = {
  // ── Language ──
  'Language': 'भाषा',
  'Choose your language': 'अपनी भाषा चुनें',
  'The app will show text in the language you pick.': 'आप जो भाषा चुनेंगे, ऐप उसी में दिखेगा।',
  'Language changed': 'भाषा बदल दी गई',
  'Appearance': 'थीम',
  'Light': 'लाइट',
  'Dark': 'डार्क',
  'Same as phone': 'फ़ोन जैसा',

  // ── Driver details (live ride, trip details) ──
  'Driver details': 'ड्राइवर की जानकारी',
  'New driver': 'नए ड्राइवर',
  'Trips completed': 'पूरी की गई यात्राएँ',
  'Vehicle type': 'गाड़ी का प्रकार',
  'Model': 'मॉडल',
  'Vehicle': 'गाड़ी',
  'Drives your car': 'आपकी गाड़ी चलाएँगे',
  'Drove your car': 'आपकी गाड़ी चलाई',
  'Look for this number plate': 'यह नंबर प्लेट देखें',
  'Call': 'कॉल',
  'Message': 'मैसेज',
  'Call driver': 'ड्राइवर को कॉल करें',
  'Message driver': 'ड्राइवर को मैसेज करें',
  'On Gora since {date}': '{date} से गोरा पर',
  '{n} years on Gora': '{n} साल से गोरा पर',
  '1 year on Gora': '1 साल से गोरा पर',
  '{n} trips': '{n} यात्राएँ',
  '1 trip': '1 यात्रा',
  // ── Shared utils (duration, driver distance, payment outcome) ──
  '{h} h': '{h} घंटे',
  '{h} h {m} min': '{h} घंटे {m} मिनट',
  'Driver is {parts} away': 'ड्राइवर {parts} दूर हैं',
  '{parts} to drop': 'ड्रॉप तक {parts}',
  'Paid {amount} in cash to your driver.': 'ड्राइवर को {amount} नकद दिए गए।',
  'Your Gora wallet balance was too low, so this ride is paid in cash. Please pay {amount} to your driver.': 'गोरा वॉलेट में बैलेंस कम था, इसलिए यह राइड नकद है। कृपया ड्राइवर को {amount} दें।',
  'Paid {amount} from your Gora wallet.': 'गोरा वॉलेट से {amount} का भुगतान हुआ।',
  'Paid {amount} online.': '{amount} का ऑनलाइन भुगतान हुआ।',
  'Paid online.': 'ऑनलाइन भुगतान हुआ।',
  'Please pay {amount} in cash to your driver.': 'कृपया ड्राइवर को {amount} नकद दें।',
};
