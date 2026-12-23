/// Hindi strings: Home, map, island, online/offline, SOS. See strings_hi.dart.
const Map<String, String> hiHome = {
  // ── Status sheet / GO ──
  "You're online": 'आप ऑनलाइन हैं',
  "You're offline": 'आप ऑफ़लाइन हैं',
  'Finding rides near you': 'आपके पास राइड ढूंढ रहे हैं',
  'Tap GO to start receiving ride requests': 'राइड रिक्वेस्ट पाने के लिए GO दबाएं',
  'Go online': 'ऑनलाइन जाएं',
  'Go offline': 'ऑफ़लाइन जाएं',
  'Ride preferences': 'राइड पसंद',
  'Upcoming ride · {when}': 'आने वाली राइड · {when}',
  'Ride in progress — tap to resume': 'राइड चल रही है — जारी रखने के लिए दबाएं',
  'Notifications': 'सूचनाएं',
  'Contact support': 'सहायता से संपर्क करें',
  'Account on hold': 'अकाउंट होल्ड पर है',
  'Money added. Wallet balance ₹{amount}': 'पैसे जुड़ गए। वॉलेट बैलेंस ₹{amount}',
  'Your zone changed to {zone}': 'आपका ज़ोन बदलकर {zone} हो गया',
  "You're online, but outside every service zone. Move into your zone to get ride requests.":
      'आप ऑनलाइन हैं, पर किसी सर्विस ज़ोन में नहीं हैं। राइड रिक्वेस्ट पाने के लिए अपने ज़ोन में जाएं।',
  'Could not reach Gora, so you are still offline. Check your internet and try again.':
      'Gora से कनेक्ट नहीं हो पाया, इसलिए आप अभी भी ऑफ़लाइन हैं। इंटरनेट चेक करके फिर कोशिश करें।',
  'You are still offline: ride alerts need location access. Allow location (and notifications) for Gora Captain, then go online again.':
      'आप अभी भी ऑफ़लाइन हैं: राइड अलर्ट के लिए लोकेशन चाहिए। Gora Captain को लोकेशन (और नोटिफ़िकेशन) की अनुमति दें, फिर ऑनलाइन जाएं।',
  'You are still offline: ride alerts need location access. Allow location for Gora Captain, then go online again.':
      'आप अभी भी ऑफ़लाइन हैं: राइड अलर्ट के लिए लोकेशन चाहिए। Gora Captain को लोकेशन की अनुमति दें, फिर ऑनलाइन जाएं।',
  'You are still offline: location is turned off for Gora Captain. Allow it in the phone\'s Settings › Apps, then go online again.':
      'आप अभी भी ऑफ़लाइन हैं: Gora Captain के लिए लोकेशन बंद है। फ़ोन की सेटिंग › ऐप्स में इसे चालू करें, फिर ऑनलाइन जाएं।',
  'You are still offline: the online service could not start. Please try again.':
      'आप अभी भी ऑफ़लाइन हैं: ऑनलाइन सर्विस शुरू नहीं हो पाई। फिर कोशिश करें।',
  'Could not go online. Please try again.': 'ऑनलाइन नहीं जा सके। फिर कोशिश करें।',
  // A shared vehicle (shift taxi) refused at GO.
  'You are still offline': 'आप अभी भी ऑफ़लाइन हैं',
  'Another driver is online with this vehicle right now. Go online once they go offline, or switch vehicles in My vehicles.':
      'इस गाड़ी के साथ अभी कोई दूसरा ड्राइवर ऑनलाइन है। उनके ऑफ़लाइन होने के बाद ऑनलाइन जाएं, या "मेरी गाड़ियाँ" में गाड़ी बदलें।',
  'The owner has removed your access to this vehicle. Choose another vehicle in My vehicles.':
      'मालिक ने इस गाड़ी पर आपकी पहुँच हटा दी है। "मेरी गाड़ियाँ" में दूसरी गाड़ी चुनें।',

  // ── Online notification (background) ──
  'Tap to open Gora Captain · waiting for ride requests': 'Gora Captain खोलने के लिए दबाएं · राइड रिक्वेस्ट का इंतज़ार',

  // ── Request feed banners ──
  'Account not approved yet': 'अकाउंट अभी मंज़ूर नहीं हुआ',
  'You will get ride requests once your account is approved.': 'अकाउंट मंज़ूर होते ही आपको राइड रिक्वेस्ट मिलेंगी।',
  'No ride requests while your account is on hold. Please contact support.':
      'अकाउंट होल्ड पर रहते हुए राइड रिक्वेस्ट नहीं आएंगी। कृपया सपोर्ट से बात करें।',
  'Wallet balance too low': 'वॉलेट बैलेंस बहुत कम है',
  'Recharge your wallet to receive ride requests.': 'राइड रिक्वेस्ट पाने के लिए वॉलेट रिचार्ज करें।',
  'You are offline on the server': 'सर्वर पर आप ऑफ़लाइन हैं',
  'Reconnecting… If this stays, go offline and online again.': 'फिर से जोड़ रहे हैं… ऐसा ही रहे तो ऑफ़लाइन होकर फिर ऑनलाइन जाएं।',
  'You have a ride': 'आपके पास एक राइड है',
  'New requests come once your current or upcoming ride is done.': 'अभी की या आने वाली राइड पूरी होने के बाद नई रिक्वेस्ट आएंगी।',
  'Requests paused': 'रिक्वेस्ट रुकी हुई हैं',
  '{why}. Open requests are still shown.': '{why}। खुली रिक्वेस्ट अभी भी दिख रही हैं।',
  'Too many rejections — new requests paused until {time}': 'बहुत सी रिक्वेस्ट मना कीं — {time} तक नई रिक्वेस्ट रुकी हैं',

  // ── Map ──
  'You are here': 'आप यहां हैं',
  'Re-centre': 'मेरी लोकेशन पर जाएं',
  'Peak areas': 'ज़्यादा बुकिंग वाले इलाके',
  'Most bookings, last hour': 'पिछले एक घंटे में सबसे ज़्यादा बुकिंग',
  'Busy at this hour': 'इस समय ज़्यादा बुकिंग',
  'Ride service not available here — move into your zone': 'यहां राइड सर्विस नहीं है — अपने ज़ोन में जाएं',
  "You're online, but no ride requests come outside the service zones.":
      'आप ऑनलाइन हैं, पर सर्विस ज़ोन के बाहर राइड रिक्वेस्ट नहीं आतीं।',
  'Emergency SOS': 'इमरजेंसी SOS',

  // ── Dynamic Island ──
  'just now': 'अभी',
  '{n}m ago': '{n} मिनट पहले',
  '{n}h ago': '{n} घंटे पहले',
  '{n}d ago': '{n} दिन पहले',
  '1 ride': '1 राइड',
  '{n} rides': '{n} राइड',
  'Today': 'आज',
  'earned': 'कमाई',
  'Last ride': 'पिछली राइड',
  'loading': 'लोड हो रहा है',
  'No rides yet': 'अभी कोई राइड नहीं',
  'fare': 'किराया',
  'This week': 'इस हफ़्ते',
  'last 7 days': 'पिछले 7 दिन',
  'Wallet': 'वॉलेट',
  'top up': 'टॉप अप करें',
  'balance': 'बैलेंस',
  'Acceptance': 'स्वीकार दर',
  'last 24 h': 'पिछले 24 घंटे',
  'Rating': 'रेटिंग',
  'from riders': 'राइडर्स से',
  'no ratings yet': 'अभी कोई रेटिंग नहीं',
  "Close today's stats": 'आज के आंकड़े बंद करें',
  "Today's earnings, open stats": 'आज की कमाई, आंकड़े खोलें',
  "TODAY'S EARNINGS": 'आज की कमाई',
  'Top up': 'टॉप अप',
  'See earnings': 'कमाई देखें',
  'Close': 'बंद करें',
  'Acceptance rate': 'स्वीकार दर',
  'Acceptance rate: {n}%': 'स्वीकार दर: {n}%',
  'Your rating: {r}': 'आपकी रेटिंग: {r}',
  'Your rating': 'आपकी रेटिंग',
  'The share of ride requests offered to you in the last 24 hours that you accepted. Accepting more keeps you first in line for nearby requests; rejecting many in a short time pauses new requests for a while.':
      'पिछले 24 घंटों में आपको मिली राइड रिक्वेस्ट में से आपने कितनी स्वीकार कीं। ज़्यादा स्वीकार करने से पास की रिक्वेस्ट पहले आपको मिलती हैं; कम समय में बहुत सी मना करने पर कुछ देर नई रिक्वेस्ट रुक जाती हैं।',
  'The average of the stars riders gave you after their rides. Arriving on time, a clean vehicle and a safe, polite ride raise it.':
      'राइड के बाद राइडर्स ने आपको जो स्टार दिए, उनका औसत। समय पर पहुंचना, साफ़ गाड़ी और सुरक्षित, अच्छा व्यवहार इसे बढ़ाते हैं।',
  'Cash rides paused': 'कैश राइड रुकी हैं',
  'Low wallet balance': 'वॉलेट बैलेंस कम है',
  'Wallet negative — cash rides are paused. Recharge to get cash rides again; online and wallet rides still come.':
      'वॉलेट माइनस में है — कैश राइड रुकी हैं। कैश राइड फिर पाने के लिए रिचार्ज करें; ऑनलाइन और वॉलेट राइड आती रहेंगी।',
  'Your wallet balance is low. Please recharge to continue': 'आपका वॉलेट बैलेंस कम है। जारी रखने के लिए रिचार्ज करें',

  // ── Account page (opened from the avatar) ──
  'Back': 'वापस',

  // ── "Can I get rides?" check ──
  'Check if I can get rides': 'देखें कि मुझे राइड मिलेंगी या नहीं',
  'Internet, location, documents, wallet and zone — in one tap': 'इंटरनेट, लोकेशन, डॉक्यूमेंट, वॉलेट और ज़ोन — एक बार में',
  'Ride check': 'राइड चेक',
  'Can I get rides?': 'क्या मुझे राइड मिलेंगी?',
  'Checking everything a ride request needs…': 'राइड रिक्वेस्ट के लिए ज़रूरी सब कुछ चेक कर रहे हैं…',
  'Checked just now': 'अभी चेक किया',
  "All good — you'll get rides": 'सब ठीक है — आपको राइड मिलेंगी',
  'Fix {n} to get rides': 'राइड पाने के लिए {n} ठीक करें',
  '1 thing': '1 चीज़',
  '{n} things': '{n} चीज़ें',
  'Check again': 'फिर से चेक करें',
  'Checking…': 'चेक हो रहा है…',
  'Internet': 'इंटरनेट',
  'Location on': 'लोकेशन चालू',
  'Online status': 'ऑनलाइन स्टेटस',
  'Documents verified': 'डॉक्यूमेंट वेरिफ़ाइड',
  'Face verified': 'चेहरा वेरिफ़ाइड',
  'Wallet balance OK': 'वॉलेट बैलेंस ठीक',
  'Inside your zone': 'अपने ज़ोन में',
  'Try again': 'फिर से कोशिश करें',
  'Turn on location': 'लोकेशन चालू करें',
  'Allow location': 'लोकेशन की अनुमति दें',
  'Open settings': 'सेटिंग खोलें',
  'View documents': 'डॉक्यूमेंट देखें',
  'Verify face': 'चेहरा वेरिफ़ाई करें',
  'My zone': 'मेरा ज़ोन',
  'Show map': 'मैप दिखाएं',
  'No internet — Gora could not be reached': 'इंटरनेट नहीं है — Gora से कनेक्ट नहीं हो पाया',
  'Internet is slow ({s} s) — ride requests may come late': 'इंटरनेट धीमा है ({s} सेकंड) — राइड रिक्वेस्ट देर से आ सकती हैं',
  'Connected · {ms} ms': 'कनेक्टेड · {ms} ms',
  'Location is blocked for Gora Captain — allow it in Settings': 'Gora Captain के लिए लोकेशन बंद है — सेटिंग में चालू करें',
  'Location permission not given': 'लोकेशन की अनुमति नहीं दी गई',
  'Phone location (GPS) is off': 'फ़ोन की लोकेशन (GPS) बंद है',
  "You're offline — go online to get ride requests": 'आप ऑफ़लाइन हैं — राइड रिक्वेस्ट के लिए ऑनलाइन जाएं',
  'Gora has you offline — reconnecting': 'Gora पर आप ऑफ़लाइन हैं — फिर से जोड़ रहे हैं',
  'Online · new requests paused for a while after many rejections': 'ऑनलाइन · बहुत सी रिक्वेस्ट मना करने से नई रिक्वेस्ट कुछ देर रुकी हैं',
  'Online · you have a ride, new requests come after it': 'ऑनलाइन · आपके पास राइड है, उसके बाद नई रिक्वेस्ट आएंगी',
  'Driving licence': 'ड्राइविंग लाइसेंस',
  'RC': 'RC',
  'Aadhaar': 'आधार',
  'PAN': 'PAN',
  'Insurance': 'इंश्योरेंस',
  'Could not load your profile': 'आपकी प्रोफ़ाइल लोड नहीं हो पाई',
  'Your account is on hold — contact support': 'आपका अकाउंट होल्ड पर है — सपोर्ट से बात करें',
  'Your account is blocked — contact support': 'आपका अकाउंट ब्लॉक है — सपोर्ट से बात करें',
  '{doc} was rejected — upload it again': '{doc} रिजेक्ट हुआ — फिर से अपलोड करें',
  'Your application was rejected — contact support': 'आपका आवेदन रिजेक्ट हुआ — सपोर्ट से बात करें',
  'Your documents are still being checked': 'आपके डॉक्यूमेंट अभी चेक हो रहे हैं',
  'Account approved': 'अकाउंट मंज़ूर',
  'Face check needed before your next ride': 'अगली राइड से पहले चेहरा चेक ज़रूरी है',
  'Face did not match — verify again': 'चेहरा मैच नहीं हुआ — फिर से वेरिफ़ाई करें',
  'Could not load your wallet': 'आपका वॉलेट लोड नहीं हो पाया',
  'Wallet {bal} is below the {limit} limit — no ride requests until you top up':
      'वॉलेट {bal} है, {limit} की सीमा से कम — टॉप अप करने तक राइड रिक्वेस्ट नहीं आएंगी',
  'Wallet {bal} — cash rides paused, online rides still come': 'वॉलेट {bal} — कैश राइड रुकी हैं, ऑनलाइन राइड आती रहेंगी',
  '{bal} balance': '{bal} बैलेंस',
  'Could not load your zone': 'आपका ज़ोन लोड नहीं हो पाया',
  'Your zone is not active right now — contact support': 'आपका ज़ोन अभी चालू नहीं है — सपोर्ट से बात करें',
  'No zone is set for you yet': 'आपका ज़ोन अभी तय नहीं है',
  'Your location is not known yet, so the zone cannot be checked': 'आपकी लोकेशन अभी पता नहीं, इसलिए ज़ोन चेक नहीं हो सका',
  'Inside {zone}': '{zone} के अंदर',
  "You're in {here} — your zone is {zone}": 'आप {here} में हैं — आपका ज़ोन {zone} है',
  'Could not check this': 'यह चेक नहीं हो सका',

  // ── Floating bubble ──
  'Open Gora Captain': 'Gora Captain खोलें',
  'Gora Captain bubble': 'Gora Captain बबल',
  'Tap the bubble to open Gora Captain': 'Gora Captain खोलने के लिए बबल दबाएं',
  'Show the Gora Captain bubble?': 'Gora Captain बबल दिखाएं?',
  'While you are online and using another app — maps, music, a call — a small Gora Captain bubble stays on the screen. Tap it to come back and take ride requests.\n\nAndroid will ask you to allow "Display over other apps" for Gora Captain.':
      'जब आप ऑनलाइन हों और कोई दूसरा ऐप — मैप, गाने, कॉल — इस्तेमाल कर रहे हों, तब स्क्रीन पर Gora Captain का छोटा बबल दिखेगा। उसे दबाकर वापस आएं और राइड रिक्वेस्ट लें।\n\nAndroid आपसे Gora Captain के लिए "दूसरे ऐप्स के ऊपर दिखाएं" की अनुमति मांगेगा।',
  'Not now': 'अभी नहीं',
  'Allow': 'अनुमति दें',
  'Send an SOS alert?': 'SOS अलर्ट भेजें?',
  "Gora's safety team will see your location and call you.": 'गोरा की सेफ़्टी टीम आपकी लोकेशन देखेगी और आपको कॉल करेगी।',
  'Send SOS': 'SOS भेजें',
  'Choose the one service you take': 'आप कौन-सी एक सेवा लेंगे, चुनें',
  'Now: {service}': 'अभी: {service}',
  // ── App-open popup (the admin's offer / announcement) ──
  'Know more': 'और जानें',
  'Announcement': 'घोषणा',
  'Could not open the link': 'लिंक नहीं खुल सका',
  // ── Batch D8: daily ride-cancel limit ──
  'Daily cancel limit reached': 'आज की कैंसिल सीमा पूरी हो गई',
  "You reached today's ride-cancel limit. You can go online again tomorrow.": 'आपने आज की राइड कैंसिल सीमा पूरी कर ली है। आप कल फिर से ऑनलाइन जा सकते हैं।',
  'You cancelled {n} rides today. The daily limit is {limit}. You can go online again tomorrow.': 'आपने आज {n} राइड कैंसिल कीं। रोज़ की सीमा {limit} है। आप कल फिर से ऑनलाइन जा सकते हैं।',
  // ── Review 2026-12-22, item 14: set offline while the app was closed ──
  'You were set offline because the app was closed. Tap Go online to get rides again.':
      'ऐप बंद हो गया था, इसलिए आपको ऑफ़लाइन कर दिया गया। फिर से राइड पाने के लिए "ऑनलाइन जाएं" दबाएँ।',
  'Your phone may be closing Gora Captain to save battery. To stay online, set Gora Captain to "Don\'t optimise" (or "Unrestricted") in the battery settings.':
      'हो सकता है आपका फ़ोन बैटरी बचाने के लिए Gora Captain को बंद कर रहा हो। ऑनलाइन बने रहने के लिए बैटरी सेटिंग में Gora Captain को "Don\'t optimise" (या "Unrestricted") पर सेट करें।',
  'Battery settings': 'बैटरी सेटिंग',
  // Bug 11 (2026-12-22): the service's notification while the server has the captain offline.
  'Sharing your location for your ride. Go online in the app to get new ride requests.':
      'आपकी राइड के लिए लोकेशन भेजी जा रही है। नई राइड रिक्वेस्ट पाने के लिए ऐप में ऑनलाइन जाएं।',
  'Open Gora Captain and go online to get ride requests.': 'राइड रिक्वेस्ट पाने के लिए Gora Captain खोलें और ऑनलाइन जाएं।',
  // an3-1223 item 1: a required update during a ride.
  'Update required — finish this ride, then update.': 'अपडेट ज़रूरी है — यह राइड पूरी करें, फिर अपडेट करें।',
  // an3-1223 item 7: the low-wallet line, written on the phone.
  'Low wallet balance (₹{balance}). Ride requests stop below ₹-{limit}. Recharge your wallet to receive ride requests.':
      'वॉलेट बैलेंस कम है (₹{balance})। बैलेंस ₹-{limit} से नीचे जाने पर राइड रिक्वेस्ट आनी बंद हो जाती हैं। राइड रिक्वेस्ट पाने के लिए वॉलेट रिचार्ज करें।',
  'Low wallet balance (₹{balance}). Recharge your wallet to receive ride requests.':
      'वॉलेट बैलेंस कम है (₹{balance})। राइड रिक्वेस्ट पाने के लिए वॉलेट रिचार्ज करें।',
};
