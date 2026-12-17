/// Hindi strings: wallet (withdraw, add balance), account extras (QR, referral,
/// levels, rewards, reports, admin chat, zone, SOS, delete account, support,
/// incentives, leaderboard, documents, FAQ), notifications, update gate,
/// location disclosure, services' messages and shared widgets. See
/// strings_hi.dart.
const Map<String, String> hiMisc = {
  // ── Withdraw ──
  'Add a bank account to withdraw to.': 'पैसे निकालने के लिए बैंक खाता जोड़ें।',
  'That bank account is no longer saved. Pick one of your accounts, or add it again.':
      'यह बैंक खाता अब सेव नहीं है। अपना कोई दूसरा खाता चुनें या इसे फिर से जोड़ें।',
  'Withdrawals are available once your account is approved.': 'अकाउंट मंज़ूर होने के बाद ही पैसे निकाल सकते हैं।',
  'Your account is on hold, so withdrawals are paused. Please contact support.':
      'आपका अकाउंट होल्ड पर है, इसलिए पैसे निकालना बंद है। कृपया सपोर्ट से बात करें।',
  'Enter a valid amount': 'सही रकम डालें',
  'Enter a whole amount': 'पूरी रकम डालें (बिना दशमलव)',
  'Minimum withdrawal is ₹{n}': 'कम से कम ₹{n} निकाल सकते हैं',
  'You can withdraw up to ₹{n}': 'आप ज़्यादा से ज़्यादा ₹{n} निकाल सकते हैं',
  'Could not load your bank accounts. Check your internet and try again.':
      'बैंक खाते लोड नहीं हुए। इंटरनेट चेक करें और फिर कोशिश करें।',
  'Ref {r}': 'रेफ़ {r}',
  'Pending': 'बाकी',
  'Rejected': 'रिजेक्ट',
  'Add bank account': 'बैंक खाता जोड़ें',
  'Account holder name': 'खाताधारक का नाम',
  'Bank name': 'बैंक का नाम',
  'Account number': 'खाता नंबर',
  'IFSC code': 'IFSC कोड',
  'Please fill in all fields': 'कृपया सभी जानकारी भरें',
  'Bank account added': 'बैंक खाता जुड़ गया',
  'Failed to add bank account': 'बैंक खाता नहीं जुड़ा',
  'Could not add the bank account. Check your internet and try again.':
      'बैंक खाता नहीं जुड़ा। इंटरनेट चेक करें और फिर कोशिश करें।',
  'Select a bank account': 'बैंक खाता चुनें',
  'Add account': 'खाता जोड़ें',
  'You already have a withdrawal request pending.': 'आपकी एक निकासी रिक्वेस्ट पहले से बाकी है।',
  'Withdrawal failed': 'पैसे नहीं निकले',
  'Withdrawal failed. Check your internet and try again.': 'पैसे नहीं निकले। इंटरनेट चेक करें और फिर कोशिश करें।',
  'Withdraw Earnings': 'कमाई निकालें',
  'Account holder: {name}': 'खाताधारक: {name}',
  '₹{amt} is on hold for a withdrawal being processed (not in the balance above).':
      '₹{amt} एक निकासी के लिए होल्ड पर है जो प्रोसेस हो रही है (ऊपर के बैलेंस में शामिल नहीं)।',
  'Enter amount': 'रकम डालें',
  'Min ₹{n}': 'कम से कम ₹{n}',
  'Bank account': 'बैंक खाता',
  'Add a bank account to withdraw': 'पैसे निकालने के लिए बैंक खाता जोड़ें',
  'A/C: {n}': 'खाता: {n}',
  'IFSC: {code}': 'IFSC: {code}',
  'Withdraw now': 'अभी निकालें',
  'Your withdrawals': 'आपकी निकासी',
  'Wallet balance: ₹{b}.': 'वॉलेट बैलेंस: ₹{b}।',
  'Withdrawal requested — ₹{amt} is on hold until it is paid out.':
      'निकासी की रिक्वेस्ट भेज दी — ₹{amt} पेमेंट होने तक होल्ड पर है।',
  // ── Add balance + payments ──
  'Enter an amount': 'रकम डालें',
  'Minimum is ₹{n}': 'कम से कम ₹{n}',
  'Maximum is ₹{n}': 'ज़्यादा से ज़्यादा ₹{n}',
  'Payment failed': 'पेमेंट नहीं हुआ',
  'Money is added to your Gora wallet instantly after payment.':
      'पेमेंट होते ही पैसे आपके Gora वॉलेट में जुड़ जाते हैं।',
  'Min ₹{min} · Max ₹{max} per payment': 'एक बार में कम से कम ₹{min} · ज़्यादा से ज़्यादा ₹{max}',
  'Online recharge is not available yet. Please contact support to add balance.':
      'ऑनलाइन रिचार्ज अभी चालू नहीं है। बैलेंस जोड़ने के लिए सपोर्ट से बात करें।',
  'Add ₹{n}': '₹{n} जोड़ें',
  'Secured by Razorpay · UPI, cards, net banking': 'Razorpay से सुरक्षित · UPI, कार्ड, नेट बैंकिंग',
  'Could not start payment': 'पेमेंट शुरू नहीं हुआ',
  'Payment not configured. Please contact support to add balance.':
      'पेमेंट अभी सेट नहीं है। बैलेंस जोड़ने के लिए सपोर्ट से बात करें।',
  'Payment received but not confirmed yet. It will show in your wallet shortly.':
      'पेमेंट मिल गया, पर अभी पक्का नहीं हुआ। थोड़ी देर में वॉलेट में दिख जाएगा।',
  'Payment cancelled': 'पेमेंट रद्द हुआ',
  'Could not open payment. Please try again.': 'पेमेंट नहीं खुला। कृपया फिर कोशिश करें।',
  'Payment is not set up yet. Please contact support.': 'पेमेंट अभी सेट नहीं है। कृपया सपोर्ट से बात करें।',
  'Payment received but not confirmed yet. Pull down to refresh in a moment.':
      'पेमेंट मिल गया, पर अभी पक्का नहीं हुआ। थोड़ी देर में नीचे खींचकर रिफ़्रेश करें।',
  // ── QR, referral, levels, rewards, reports, admin chat ──
  'Could not save the QR — check your connection': 'QR सेव नहीं हुआ — इंटरनेट चेक करें',
  'Payment QR updated': 'पेमेंट QR अपडेट हो गया',
  'My QR Code': 'मेरा QR कोड',
  'No payment QR yet': 'अभी कोई पेमेंट QR नहीं है',
  'Your Payment QR': 'आपका पेमेंट QR',
  'Riders can scan this to pay you directly (UPI / GPay / PhonePe).':
      'राइडर इसे स्कैन करके आपको सीधे पेमेंट कर सकते हैं (UPI / GPay / PhonePe)।',
  'Upload QR Code': 'QR कोड अपलोड करें',
  'Change QR Code': 'QR कोड बदलें',
  'Code copied!': 'कोड कॉपी हो गया!',
  'Join Gora Cabs as a driver! Use my referral code {code} while signing up and we both earn rewards.':
      'Gora Cabs में ड्राइवर बनें! साइन अप करते समय मेरा रेफ़रल कोड {code} डालें, हम दोनों को इनाम मिलेगा।',
  'Invite text copied — paste in WhatsApp / SMS': 'इनवाइट मैसेज कॉपी हो गया — WhatsApp / SMS में पेस्ट करें',
  'Refer & Earn': 'रेफ़र करें और कमाएं',
  'Invite Drivers, Earn ₹{n}!': 'ड्राइवर बुलाएं, ₹{n} कमाएं!',
  'Your friend also gets ₹{n} on joining': 'जुड़ने पर आपके दोस्त को भी ₹{n} मिलेंगे',
  'Referrals': 'रेफ़रल',
  'Share Invite': 'इनवाइट शेयर करें',
  'How it works': 'यह कैसे काम करता है',
  '1. Share your code with a driver friend': '1. अपना कोड किसी ड्राइवर दोस्त को भेजें',
  '2. They enter it while creating their profile': '2. वे प्रोफ़ाइल बनाते समय यह कोड डालें',
  '3. When Gora approves their account, the reward is added to both wallets':
      '3. Gora के उनका अकाउंट अप्रूव करने पर इनाम दोनों के वॉलेट में जुड़ जाता है',
  'My Reports': 'मेरी रिपोर्ट',
  'Total Earnings': 'कुल कमाई',
  '{n} total rides': 'कुल {n} राइड',
  'Total rides': 'कुल राइड',
  "Today's km": 'आज के किमी',
  'Support Chat': 'सपोर्ट चैट',
  'Start a conversation with support': 'सपोर्ट से बात शुरू करें',
  'Type message...': 'मैसेज लिखें...',
  // ── Zone ──
  'Could not reach the server. Check your connection.': 'सर्वर से कनेक्ट नहीं हो पाया। इंटरनेट चेक करें।',
  'Turn off automatic zone?': 'ऑटोमैटिक ज़ोन बंद करें?',
  'Your zone will stay as it is. Only support can turn automatic zone on again — ask for a zone change if you move cities.':
      'आपका ज़ोन जैसा है वैसा ही रहेगा। ऑटोमैटिक ज़ोन दोबारा सिर्फ़ सपोर्ट चालू कर सकता है — शहर बदलें तो ज़ोन बदलने की रिक्वेस्ट भेजें।',
  'Keep it': 'रहने दें',
  'Turn off': 'बंद करें',
  'Automatic zone change turned off': 'ऑटोमैटिक ज़ोन बदलना बंद हो गया',
  'No other zone is available right now': 'अभी कोई दूसरा ज़ोन उपलब्ध नहीं है',
  'Request sent. The admin will review it.': 'रिक्वेस्ट भेज दी। एडमिन इसे देखेंगे।',
  'Request withdrawn': 'रिक्वेस्ट वापस ले ली',
  'Changed automatically by your location': 'आपकी लोकेशन से अपने-आप बदला',
  'Your request, approved by admin': 'आपकी रिक्वेस्ट, एडमिन ने मंज़ूर की',
  'Changed by admin': 'एडमिन ने बदला',
  'Changed': 'बदला गया',
  'Current zone': 'अभी का ज़ोन',
  'Not assigned yet': 'अभी तय नहीं',
  'Automatic zone is on': 'ऑटोमैटिक ज़ोन चालू है',
  'Managed by admin — when you go online inside another zone, you move to that zone':
      'एडमिन ने चालू किया है — किसी दूसरे ज़ोन में ऑनलाइन होने पर आप उसी ज़ोन में चले जाएंगे',
  'Zone change requested': 'ज़ोन बदलने की रिक्वेस्ट भेजी है',
  'To {zone}{date} — waiting for admin approval': '{zone}{date} के लिए — एडमिन की मंज़ूरी का इंतज़ार',
  'a new zone': 'नया ज़ोन',
  'Request a different zone': 'कोई और ज़ोन मांगें',
  'Request zone change': 'ज़ोन बदलने की रिक्वेस्ट',
  'The admin reviews every zone change request.': 'ज़ोन बदलने की हर रिक्वेस्ट एडमिन देखते हैं।',
  'Recent zone changes': 'हाल में ज़ोन बदलाव',
  'No zone changes yet': 'अभी तक ज़ोन नहीं बदला',
  'No zone': 'कोई ज़ोन नहीं',
  'Choose the zone you want to drive in': 'वह ज़ोन चुनें जहाँ आप गाड़ी चलाना चाहते हैं',
  'Note for the admin (optional)': 'एडमिन के लिए नोट (ज़रूरी नहीं)',
  'Send request': 'रिक्वेस्ट भेजें',
  // ── City change (lib/features/account/widgets/city_change_alert.dart) ──
  'City Change Alert': 'शहर बदलने की चेतावनी',
  'Current City': 'अभी का शहर',
  'New City': 'नया शहर',
  'Your current plan is valid only for {city}.': 'आपका अभी का प्लान सिर्फ़ {city} के लिए है।',
  'To receive bookings in {city}, you need to activate a {city} plan.': '{city} में बुकिंग पाने के लिए आपको {city} का प्लान लेना होगा।',
  'To ride without commission in {city}, activate a {city} plan. Until then, the normal commission applies.':
      '{city} में बिना कमीशन राइड के लिए {city} का प्लान लें। तब तक सामान्य कमीशन लगेगा।',
  'After switching, your {city} plan will expire.': 'शहर बदलने के बाद आपका {city} वाला प्लान ख़त्म हो जाएगा।',
  '1 day left on {plan} will be lost. No refund.': '{plan} का बचा हुआ 1 दिन चला जाएगा। पैसे वापस नहीं होंगे।',
  '{n} days left on {plan} will be lost. No refund.': '{plan} के बचे हुए {n} दिन चले जाएंगे। पैसे वापस नहीं होंगे।',
  'Your {plan} works in {city}. It stays active.': 'आपका {plan} {city} में चलता है। यह चालू रहेगा।',
  'You will get bookings in {city} after switching.': 'शहर बदलने के बाद आपको {city} में बुकिंग मिलेंगी।',
  'Do you want to continue?': 'क्या आप आगे बढ़ना चाहते हैं?',
  'Change City': 'शहर बदलें',
  'You are now in {zone} Zone.': 'आप अभी {zone} ज़ोन में हैं।',
  'Switch your city to {zone}?': 'क्या अपना शहर {zone} कर दें?',
  'Yes': 'हाँ',
  'No': 'नहीं',
  'Choose your new city': 'अपना नया शहर चुनें',
  'Your city changes at once. A Captain Pass works only in the city it was bought in.':
      'शहर तुरंत बदल जाता है। कैप्टन पास सिर्फ़ उसी शहर में चलता है जहाँ लिया गया था।',
  'City changed to {city}': 'शहर बदलकर {city} हो गया',
  'City changed to {city}. Your old plan has ended.': 'शहर बदलकर {city} हो गया। आपका पुराना प्लान ख़त्म हो गया।',
  'You are offline now. Get a Captain Pass for {city} to go online.': 'आप अभी ऑफ़लाइन हैं। ऑनलाइन होने के लिए {city} का कैप्टन पास लें।',
  'Changed by you': 'आपने बदला',
  'You said Yes to the zone question': 'ज़ोन वाले सवाल पर आपने हाँ कहा',
  'Finish your current ride before changing city': 'शहर बदलने से पहले अभी की राइड पूरी करें',
  'This city is not available': 'यह शहर उपलब्ध नहीं है',
  'Your city just changed. Please try again.': 'आपका शहर अभी बदला है। फिर से कोशिश करें।',
  'Could not change your city. Please try again.': 'शहर नहीं बदल पाया। फिर से कोशिश करें।',
  'Starts now and is valid for 1 day. Your {city} pass ends now — no refund.':
      'अभी से शुरू, 1 दिन के लिए। आपका {city} वाला पास अभी ख़त्म होगा — पैसे वापस नहीं होंगे।',
  'Starts now and is valid for {d} days. Your {city} pass ends now — no refund.':
      'अभी से शुरू, {d} दिन के लिए। आपका {city} वाला पास अभी ख़त्म होगा — पैसे वापस नहीं होंगे।',
  'its own city': 'अपने शहर',
  'City changed': 'शहर बदला',
  '{from} → ended {date}': '{from} → {date} को ख़त्म',
  'A pass bought while another is active in this city starts after the current one ends.':
      'इस शहर में एक पास चालू रहते हुए लिया गया नया पास, पुराने के ख़त्म होने के बाद शुरू होता है।',
  'Works only in {city}': 'सिर्फ़ {city} में चलेगा',
  'Not valid in your current city. It works only in {city}.': 'आपके अभी के शहर में मान्य नहीं। यह सिर्फ़ {city} में चलता है।',
  'A pass works only in the city you buy it in ({city}). Changing city ends it — no refund.':
      'पास सिर्फ़ उसी शहर में चलता है जहाँ आप उसे लेते हैं ({city})। शहर बदलने पर पास ख़त्म हो जाता है — पैसे वापस नहीं होते।',
  // ── SOS ──
  'Could not load your emergency contacts': 'आपके इमरजेंसी कॉन्टैक्ट लोड नहीं हुए',
  'Add SOS Contact': 'SOS कॉन्टैक्ट जोड़ें',
  'Relation': 'रिश्ता',
  'Name and phone are required': 'नाम और फ़ोन नंबर ज़रूरी हैं',
  'Send SOS alert?': 'SOS अलर्ट भेजें?',
  'Your live location will be sent to the control room immediately.':
      'आपकी लाइव लोकेशन तुरंत कंट्रोल रूम को भेजी जाएगी।',
  'Could not send the alert — call 112 directly': 'अलर्ट नहीं गया — सीधे 112 पर कॉल करें',
  'SOS alert sent. The control room has your location.': 'SOS अलर्ट भेज दिया। कंट्रोल रूम के पास आपकी लोकेशन है।',
  'Add contact': 'कॉन्टैक्ट जोड़ें',
  'In an emergency, press SOS to alert the control room with your live location.':
      'इमरजेंसी में SOS दबाएं, कंट्रोल रूम को आपकी लाइव लोकेशन के साथ अलर्ट जाएगा।',
  'SENDING…': 'भेज रहे हैं…',
  'SEND SOS ALERT': 'SOS अलर्ट भेजें',
  'No emergency contacts yet. Tap + to add someone who should be called if you need help.':
      'अभी कोई इमरजेंसी कॉन्टैक्ट नहीं है। + दबाकर किसी ऐसे व्यक्ति को जोड़ें जिसे मदद के समय कॉल किया जाए।',
  // ── Delete account ──
  'Delete your account?': 'अपना अकाउंट डिलीट करें?',
  'We will send your request to the admin. Your account is deleted only after they review and approve it. You can withdraw the request until then.':
      'हम आपकी रिक्वेस्ट एडमिन को भेजेंगे। उनके देखने और मंज़ूरी देने के बाद ही अकाउंट डिलीट होगा। तब तक आप रिक्वेस्ट वापस ले सकते हैं।',
  'Yes, request deletion': 'हाँ, डिलीट की रिक्वेस्ट भेजें',
  'Deletion requested. The admin will review it.': 'डिलीट की रिक्वेस्ट भेज दी। एडमिन इसे देखेंगे।',
  'Request withdrawn. Your account stays active.': 'रिक्वेस्ट वापस ले ली। आपका अकाउंट चालू रहेगा।',
  'Could not load': 'लोड नहीं हुआ',
  'Deletion requested on {date} — waiting for admin': '{date} को डिलीट की रिक्वेस्ट भेजी — एडमिन का इंतज़ार',
  'Deletion requested — waiting for admin': 'डिलीट की रिक्वेस्ट भेजी — एडमिन का इंतज़ार',
  'The admin reviews your request before the account is deleted. Changed your mind? Withdraw the request and your account stays as it is.':
      'अकाउंट डिलीट होने से पहले एडमिन आपकी रिक्वेस्ट देखते हैं। मन बदल गया? रिक्वेस्ट वापस लें, आपका अकाउंट जैसा है वैसा रहेगा।',
  'Withdraw request': 'रिक्वेस्ट वापस लें',
  'The admin reviews this request': 'एडमिन यह रिक्वेस्ट देखते हैं',
  'Your account is not deleted straight away. Our team checks your request first, and you can withdraw it until then.':
      'आपका अकाउंट तुरंत डिलीट नहीं होता। पहले हमारी टीम रिक्वेस्ट देखती है, और तब तक आप इसे वापस ले सकते हैं।',
  'Why are you leaving?': 'आप क्यों जा रहे हैं?',
  'I no longer need the app': 'अब मुझे ऐप की ज़रूरत नहीं',
  'I have another account': 'मेरा दूसरा अकाउंट है',
  'Privacy concerns': 'प्राइवेसी की चिंता',
  'Too expensive': 'बहुत महंगा है',
  'Bad experience': 'अनुभव अच्छा नहीं रहा',
  'Anything else? (optional)': 'कुछ और? (ज़रूरी नहीं)',
  'Tell us more': 'हमें और बताएं',
  'Request account deletion': 'अकाउंट डिलीट की रिक्वेस्ट भेजें',
  // ── Support tickets ──
  'In Progress': 'चल रहा है',
  'Open': 'खुला',
  'Resolved': 'सुलझ गया',
  'Closed': 'बंद',
  'New ticket': 'नया टिकट',
  'No support tickets yet': 'अभी कोई सपोर्ट टिकट नहीं',
  'Ticket': 'टिकट',
  'Please enter a subject and a message': 'कृपया विषय और मैसेज लिखें',
  'Ticket created': 'टिकट बन गया',
  'Failed to create ticket': 'टिकट नहीं बना',
  'New Support Ticket': 'नया सपोर्ट टिकट',
  'Subject': 'विषय',
  'Brief summary of the issue': 'समस्या कम शब्दों में',
  'Message': 'मैसेज',
  'Describe your issue...': 'अपनी समस्या बताएं...',
  'Submit Ticket': 'टिकट भेजें',
  'No messages yet': 'अभी कोई मैसेज नहीं',
  'This ticket is closed.': 'यह टिकट बंद है।',
  'This ticket is resolved.': 'यह टिकट सुलझ गया है।',
  'Type a reply...': 'जवाब लिखें...',
  // Ticket screenshots (gallery / camera, up to 3)
  'Screenshots (optional)': 'स्क्रीनशॉट (ज़रूरी नहीं)',
  'Add up to 3 screenshots of the problem': 'समस्या के 3 तक स्क्रीनशॉट जोड़ें',
  'Add screenshot': 'स्क्रीनशॉट जोड़ें',
  'You can attach up to 3 screenshots': 'आप 3 तक स्क्रीनशॉट जोड़ सकते हैं',
  'Could not reach Gora. Check your connection.': 'Gora से कनेक्ट नहीं हो पाया। अपना इंटरनेट चेक करें।',
  'Could not upload the screenshot': 'स्क्रीनशॉट अपलोड नहीं हुआ',
  'Screenshot {n}: {error}': 'स्क्रीनशॉट {n}: {error}',
  'Remove screenshot': 'स्क्रीनशॉट हटाएँ',
  'Please wait for the screenshots to upload': 'स्क्रीनशॉट अपलोड होने तक रुकें',
  'A screenshot did not upload. Retry it or remove it.': 'एक स्क्रीनशॉट अपलोड नहीं हुआ। फिर कोशिश करें या उसे हटा दें।',
  'Uploading screenshots…': 'स्क्रीनशॉट अपलोड हो रहे हैं…',
  'Your screenshots ({n})': 'आपके स्क्रीनशॉट ({n})',
  'Screenshot {n} of {total}': 'स्क्रीनशॉट {n} / {total}',
  // ── Incentives + leaderboard ──
  '{n} min left': '{n} मिनट बाकी',
  '{n}h left': '{n} घंटे बाकी',
  '{n}d left': '{n} दिन बाकी',
  '₹ {n} Bonus': '₹ {n} बोनस',
  'Could not load incentives': 'इंसेंटिव लोड नहीं हुए',
  'No incentives running right now. Check back — new bonuses are added regularly.':
      'अभी कोई इंसेंटिव नहीं चल रहा। बाद में देखें — नए बोनस आते रहते हैं।',
  'Achieved': 'पूरा हुआ',
  '₹{amount} added to your wallet': '₹{amount} आपके वॉलेट में जुड़ गए',
  '₹{amount} added to your wallet on {date}': '{date} को ₹{amount} आपके वॉलेट में जुड़ गए',
  'Target reached — bonus on its way': 'टारगेट पूरा — बोनस जल्द मिलेगा',
  'Progress: {c}/{t}': 'प्रोग्रेस: {c}/{t}',
  'No data yet': 'अभी कोई डेटा नहीं',
  'Zone: {zone}': 'ज़ोन: {zone}',
  '{name} (You)': '{name} (आप)',
  // ── FAQ + documents ──
  'How do I go online to receive rides?': 'राइड पाने के लिए ऑनलाइन कैसे जाऊं?',
  "Tap GO on the home screen. Once you are online, you'll start receiving ride requests near your location.":
      'होम स्क्रीन पर GO दबाएं। ऑनलाइन होते ही आपके आस-पास की राइड रिक्वेस्ट आने लगेंगी।',
  'How is my fare calculated?': 'मेरा किराया कैसे तय होता है?',
  'Fare = Base Fare + (Distance × Per km Rate) + (Time × Per min Rate). You can view exact rates on the Rate Card page under your account.':
      'किराया = बेस किराया + (दूरी × प्रति किमी रेट) + (समय × प्रति मिनट रेट)। सही रेट अकाउंट में रेट कार्ड पेज पर देखें।',
  'When will I receive my earnings?': 'मेरी कमाई कब मिलेगी?',
  'Cash payments are received directly from riders. For wallet and online payments, your earning is added to your in-app wallet once the rider has paid.':
      'कैश पेमेंट सीधे राइडर से मिलता है। वॉलेट और ऑनलाइन पेमेंट में, राइडर के पेमेंट करते ही आपकी कमाई ऐप के वॉलेट में जुड़ जाती है।',
  'How do I withdraw my wallet balance?': 'वॉलेट बैलेंस कैसे निकालूं?',
  "Go to Account → Wallet → Withdraw. Enter the amount and confirm. Withdrawals are paid to your bank account by Gora's team after review.":
      'अकाउंट → वॉलेट → पैसे निकालें पर जाएं। रकम डालकर कन्फ़र्म करें। Gora की टीम जांच के बाद पैसे आपके बैंक खाते में भेजती है।',
  'What should I do if a rider cancels?': 'अगर राइडर राइड रद्द कर दे तो क्या करूं?',
  "If the rider cancels after you've arrived at pickup, you may be eligible for a cancellation fee. If you have a question about it, raise a support ticket.":
      'अगर आपके पिकअप पर पहुंचने के बाद राइडर रद्द करता है, तो आपको कैंसलेशन फ़ीस मिल सकती है। इसके बारे में कोई सवाल हो तो सपोर्ट टिकट बनाएं।',
  'How do I raise a complaint about a rider?': 'राइडर की शिकायत कैसे करूं?',
  'Go to Account → Support Tickets → New Ticket. Describe your issue. Our team will reply in the ticket.':
      'अकाउंट → सपोर्ट टिकट → नया टिकट पर जाएं। अपनी समस्या लिखें। हमारी टीम टिकट में ही जवाब देगी।',
  'How is my rating calculated?': 'मेरी रेटिंग कैसे तय होती है?',
  'Your rating is the average of all rider reviews. Completing rides without cancellations and maintaining professionalism helps keep your rating high.':
      'आपकी रेटिंग सभी राइडर रिव्यू का औसत है। बिना रद्द किए राइड पूरी करने और अच्छे व्यवहार से रेटिंग ऊंची रहती है।',
  'What documents do I need to drive?': 'गाड़ी चलाने के लिए कौन-से डॉक्यूमेंट चाहिए?',
  'The ones the app asks for during registration — they depend on your vehicle. You can see yours under Account → Documents.':
      'वही जो रजिस्ट्रेशन के समय ऐप मांगता है — ये आपकी गाड़ी पर निर्भर करते हैं। अपने डॉक्यूमेंट अकाउंट → डॉक्यूमेंट में देखें।',
  'How does the referral program work?': 'रेफ़रल प्रोग्राम कैसे काम करता है?',
  'Share your referral code with other drivers from Account → Refer & earn. When they join with your code and Gora approves their account, you both get the reward shown on that page in your wallets.':
      'अकाउंट → रेफ़र करें और कमाएं से अपना रेफ़रल कोड दूसरे ड्राइवरों को भेजें। जब वे आपके कोड से जुड़ेंगे और Gora उनका अकाउंट अप्रूव करेगा, तो उस पेज पर दिखाया गया इनाम आप दोनों के वॉलेट में आएगा।',
  'What is the SOS feature?': 'SOS फ़ीचर क्या है?',
  'SOS lets you instantly alert your emergency contacts and our support team in case of danger. Go to Account → SOS Contacts to set up your contacts.':
      'खतरे के समय SOS से आप तुरंत अपने इमरजेंसी कॉन्टैक्ट और हमारी सपोर्ट टीम को अलर्ट कर सकते हैं। कॉन्टैक्ट जोड़ने के लिए अकाउंट → SOS कॉन्टैक्ट पर जाएं।',
  'Search FAQs...': 'सवाल खोजें...',
  'No questions match your search': 'आपकी खोज से कोई सवाल नहीं मिला',
  'Driving with Gora': 'Gora के साथ गाड़ी चलाना',
  'General': 'सामान्य',
  'Riders': 'राइडर',
  'Still need help?': 'अब भी मदद चाहिए?',
  // ── Support contact (App Config → Support) ──
  'Contact Gora': 'Gora से संपर्क करें',
  'Call support': 'सपोर्ट को कॉल करें',
  'WhatsApp support': 'WhatsApp पर सपोर्ट',
  'Email support': 'सपोर्ट को ईमेल करें',
  'Could not open it. {v} is copied.': 'खुल नहीं पाया। {v} कॉपी हो गया है।',
  'No image uploaded': 'कोई फ़ोटो अपलोड नहीं हुई',
  'No documents uploaded yet': 'अभी कोई डॉक्यूमेंट अपलोड नहीं हुआ',
  'Tap to view': 'देखने के लिए दबाएं',
  'Verified': 'वेरिफ़ाइड',
  // ── Notifications ──
  'No notifications': 'कोई सूचना नहीं',
  'Just now': 'अभी-अभी',
  // ── Update gate ──
  'Update required': 'अपडेट ज़रूरी है',
  'This version of Gora Captain is no longer supported. Please update to keep taking rides.':
      'Gora Captain का यह वर्शन अब नहीं चलेगा। राइड लेते रहने के लिए ऐप अपडेट करें।',
  'Update now': 'अभी अपडेट करें',
  'A new version ({v}) is available.': 'नया वर्शन ({v}) आ गया है।',
  'A new version is available.': 'नया वर्शन आ गया है।',
  'Update': 'अपडेट करें',
  // ── Location disclosure + battery ──
  'Keep ride alerts on': 'राइड अलर्ट चालू रखें',
  // ── API + session messages ──
  'Your session has expired. Please log in again.': 'आपका सेशन खत्म हो गया। कृपया फिर से लॉग इन करें।',
  'Your session has ended. Please sign in again.': 'आपका सेशन बंद हो गया। कृपया फिर से साइन इन करें।',
  'You signed in on another phone. Please sign in again.': 'आपने दूसरे फ़ोन पर साइन इन किया है। कृपया फिर से साइन इन करें।',
  'Your account is blocked. Please contact support.': 'आपका अकाउंट ब्लॉक है। कृपया सपोर्ट से बात करें।',
  'This account has been deleted.': 'यह अकाउंट डिलीट हो चुका है।',
  'No response from server (HTTP {code})': 'सर्वर से जवाब नहीं आया (HTTP {code})',
  'Unexpected response from server': 'सर्वर से गलत जवाब आया',
  'Server error ({code}). Please try again.': 'सर्वर में दिक्कत ({code})। कृपया फिर कोशिश करें।',
  'Could not read the server response. Check your connection.': 'सर्वर का जवाब पढ़ा नहीं जा सका। इंटरनेट चेक करें।',
  'Could not read the photo. Please try again.': 'फ़ोटो पढ़ी नहीं जा सकी। कृपया फिर कोशिश करें।',
  'Too many uploads. Please try again in a while.': 'बहुत ज़्यादा अपलोड हो गए। थोड़ी देर बाद फिर कोशिश करें।',
  'Upload timed out — check your connection and try again.':
      'अपलोड में बहुत समय लगा — इंटरनेट चेक करके फिर कोशिश करें।',
  'Upload failed — check your connection and try again.': 'अपलोड नहीं हुआ — इंटरनेट चेक करके फिर कोशिश करें।',
  // ── Ride alerts + tracking notifications ──
  '{n} new ride requests': '{n} नई राइड रिक्वेस्ट',
  'Nearest {fare} — tap to view': 'सबसे पास {fare} — देखने के लिए दबाएं',
  'Nearest {fare} · {route}': 'सबसे पास {fare} · {route}',
  'New Ride Request  {fare}': 'नई राइड रिक्वेस्ट  {fare}',
  'Tap to view and accept': 'देखने और लेने के लिए दबाएं',
  'Online Status': 'ऑनलाइन स्टेटस',
  'Shown while you are online and available for rides': 'जब आप ऑनलाइन हों और राइड के लिए तैयार हों, तब दिखता है',
  'Incoming Ride Requests': 'आने वाली राइड रिक्वेस्ट',
  'Alerts when a new ride request arrives': 'नई राइड रिक्वेस्ट आने पर अलर्ट',
  'New ride request!': 'नई राइड रिक्वेस्ट!',
  '{fare} — tap to open': '{fare} — खोलने के लिए दबाएं',
  'Tracking your ride': 'आपकी राइड ट्रैक हो रही है',
  'Navigating to your next stop': 'अगले स्टॉप का रास्ता दिखा रहे हैं',
  // ── Profile ──
  'My Profile': 'मेरी प्रोफ़ाइल',
  'Face verified photo': 'चेहरे से वेरिफ़ाइड फ़ोटो',
  'PERSONAL': 'निजी जानकारी',
  'Mobile': 'मोबाइल',
  'Email': 'ईमेल',
  'VEHICLE': 'गाड़ी',
  'Plate Number': 'गाड़ी का नंबर',
  'Your profile photo is the face scan taken when you registered, so riders can recognise you. It cannot be changed in the app — contact support if it needs updating.':
      'आपकी प्रोफ़ाइल फ़ोटो वही फ़ेस स्कैन है जो रजिस्ट्रेशन के समय लिया गया था, ताकि राइडर आपको पहचान सकें। इसे ऐप में नहीं बदल सकते — बदलवाना हो तो सपोर्ट से बात करें।',
  // ── Shared widgets + utils ──
  'No phone number available': 'फ़ोन नंबर नहीं है',
  'Could not open the dialer. Dial {n} — number copied.': 'डायलर नहीं खुला। {n} पर कॉल करें — नंबर कॉपी हो गया।',
  '{n} min': '{n} मिनट',
  '{h} h': '{h} घंटे',
  '{h} h {m} min': '{h} घंटे {m} मिनट',
  'Under review': 'जांच चल रही है',
  "Can't reach Gora right now. Check your internet connection.":
      'अभी Gora से कनेक्ट नहीं हो पा रहा। इंटरनेट चेक करें।',
  'Select date': 'तारीख चुनें',
  'Your account is on hold: {r}': 'आपका अकाउंट होल्ड पर है: {r}',
  'Could not go online: {e}': 'ऑनलाइन नहीं जा सके: {e}',
  'Application rejected.': 'आवेदन रिजेक्ट हो गया।',
  // ── Map ──
  'You': 'आप',
  // ── Driver fixes (Dec 2026): cancel notice, alerts, server texts ──
  'This ride was cancelled.': 'यह राइड कैंसिल हो गई।',
  'This ride was cancelled by Gora support.': 'यह राइड Gora सपोर्ट ने कैंसिल की।',
  'This ride is already complete.': 'यह राइड पहले ही पूरी हो चुकी है।',
  'This ride can no longer be marked as arrived. Go back and refresh.':
      'इस राइड पर अब "पहुँच गए" नहीं लगाया जा सकता। वापस जाकर रिफ्रेश करें।',
  'This ride can no longer be started. Go back and refresh.': 'यह राइड अब शुरू नहीं की जा सकती। वापस जाकर रिफ्रेश करें।',
  'This ride could not be found.': 'यह राइड नहीं मिली।',
  'This ride is not assigned to you.': 'यह राइड आपको नहीं दी गई है।',
  'Your account could not be found. Please log in again.': 'आपका अकाउंट नहीं मिला। कृपया फिर से लॉग इन करें।',
  'Enter the amount in whole rupees.': 'रकम पूरे रुपयों में डालें।',
  'This amount is too large.': 'यह रकम बहुत ज़्यादा है।',
  'Not enough balance in your wallet.': 'आपके वॉलेट में पर्याप्त बैलेंस नहीं है।',
  'You already have a withdrawal request pending. Please wait for it to be processed.':
      'आपकी एक निकासी रिक्वेस्ट पहले से बाकी है। कृपया उसके पूरा होने तक इंतज़ार करें।',
  'Withdrawals are not available on this account right now.': 'इस अकाउंट से अभी पैसे नहीं निकाले जा सकते।',
  'Select one of your saved bank accounts.': 'अपने सेव किए गए बैंक अकाउंट में से एक चुनें।',
  'You are {d} from this stop. Reach within {max} m to mark it reached.':
      'आप इस स्टॉप से {d} दूर हैं। पहुँचा हुआ मार्क करने के लिए {max} मीटर के अंदर आएँ।',
  'You are too far from this stop.': 'आप इस स्टॉप से बहुत दूर हैं।',
  'You already have a booking at this time, so this one cannot be accepted.':
      'इस समय आपकी पहले से एक बुकिंग है, इसलिए यह स्वीकार नहीं की जा सकती।',
  "Your phone's location (GPS) is off. Gora needs it to find rides near you and to guide you to the rider. Open Location settings to turn it on.":
      'आपके फ़ोन की लोकेशन (GPS) बंद है। आस-पास की राइड ढूँढने और राइडर तक पहुँचाने के लिए Gora को इसकी ज़रूरत है। इसे चालू करने के लिए लोकेशन सेटिंग खोलें।',
  'You are still offline: notifications are off for Gora Captain, so ride requests could not ring. Turn on notifications, then go online again.':
      'आप अभी भी ऑफ़लाइन हैं: Gora Captain के नोटिफिकेशन बंद हैं, इसलिए राइड रिक्वेस्ट की घंटी नहीं बज पाती। नोटिफिकेशन चालू करें, फिर से ऑनलाइन जाएँ।',
  'Turn on notifications': 'नोटिफिकेशन चालू करें',
  'Show ride requests on a locked phone': 'लॉक फ़ोन पर राइड रिक्वेस्ट दिखाएँ',
  'Full-screen alerts are off for Gora Captain, so a new ride request shows only as a small banner while your phone is locked. Turn on "Full-screen notifications" for Gora Captain.':
      'Gora Captain के लिए फ़ुल-स्क्रीन अलर्ट बंद हैं, इसलिए फ़ोन लॉक होने पर नई राइड रिक्वेस्ट सिर्फ़ एक छोटे बैनर में दिखती है। Gora Captain के लिए "Full-screen notifications" चालू करें।',
  'Going online…': 'ऑनलाइन हो रहे हैं…',
  'Rider cancelled this ride': 'राइडर ने यह राइड कैंसिल कर दी',
  'Ride cancelled by Gora support': 'Gora सपोर्ट ने राइड कैंसिल की',
  'A cancellation fee of ₹{amount} has been added to your wallet.': '₹{amount} का कैंसिलेशन शुल्क आपके वॉलेट में जोड़ दिया गया है।',
  'You can take your next ride now.': 'अब आप अगली राइड ले सकते हैं।',
  'Payment changed: {mode}': 'पेमेंट बदल गया: {mode}',
  'Could not verify the OTP. Check your internet and try again.': 'OTP की जांच नहीं हो पाई। इंटरनेट चेक करके फिर कोशिश करें।',
  'Collect the COD from the receiver': 'रिसीवर से COD लें',
  'Turn on full-screen alerts': 'फ़ुल-स्क्रीन अलर्ट चालू करें',
  'Full-screen alerts': 'फ़ुल-स्क्रीन अलर्ट',
  'Battery optimisation': 'बैटरी ऑप्टिमाइज़ेशन',
  'GPS on · location allowed': 'GPS चालू · लोकेशन की अनुमति है',
  'On — ride requests can ring': 'चालू — राइड रिक्वेस्ट की घंटी बज सकती है',
  'Notifications are off — ride requests cannot ring': 'नोटिफिकेशन बंद हैं — राइड रिक्वेस्ट की घंटी नहीं बज सकती',
  'Requests show on a locked phone': 'लॉक फ़ोन पर रिक्वेस्ट दिखती हैं',
  'Off — on a locked phone a request shows only as a small banner': 'बंद — लॉक फ़ोन पर रिक्वेस्ट सिर्फ़ छोटे बैनर में दिखती है',
  'Not limited — alerts keep coming with the screen off': 'कोई पाबंदी नहीं — स्क्रीन बंद होने पर भी अलर्ट आते रहेंगे',
  'Battery saver may pause ride alerts while the screen is off': 'स्क्रीन बंद होने पर बैटरी सेवर राइड अलर्ट रोक सकता है',
  // Final server contracts (accept, stops, auto-offline)
  'This ride overlaps your booking at {when}. You cannot take both.':
      'यह राइड {when} की आपकी बुकिंग से टकराती है। आप दोनों नहीं ले सकते।',
  'Your location is not updating. Turn on location (GPS) and wait a moment for it to find you, then slide again.':
      'आपकी लोकेशन अपडेट नहीं हो रही है। लोकेशन (GPS) चालू करें, थोड़ा रुकें ताकि आपकी जगह मिल जाए, फिर दोबारा स्लाइड करें।',
  'Stop marked. Your location could not be confirmed, so waiting at this stop will not be charged.':
      'स्टॉप मार्क हो गया। आपकी लोकेशन की पुष्टि नहीं हो सकी, इसलिए इस स्टॉप पर इंतज़ार का चार्ज नहीं लगेगा।',
  'Your location stopped reaching Gora for a while, so you were taken offline. Turn on location, then press GO to get rides again.':
      'कुछ देर से आपकी लोकेशन Gora तक नहीं पहुँच रही थी, इसलिए आपको ऑफ़लाइन कर दिया गया। लोकेशन चालू करें, फिर राइड पाने के लिए GO दबाएं।',
  'You were taken offline. Press GO to get rides again.': 'आपको ऑफ़लाइन कर दिया गया है। राइड पाने के लिए फिर से GO दबाएं।',
  // ── 1.6.8 store readiness: location while in use, battery settings ──
  'Location permission is off for Gora Captain. In the app settings, open Permissions → Location and choose "Allow only while using the app".':
      'Gora Captain के लिए लोकेशन की अनुमति बंद है। ऐप सेटिंग में Permissions → Location खोलें और "ऐप इस्तेमाल करते समय ही अनुमति दें" चुनें।',
  'Allow location while using the app': 'ऐप इस्तेमाल करते समय लोकेशन की अनुमति दें',
  'While the app is open — online or offline — Gora Captain uses your location to show you and your zone on the map (it is sent to Gora to look up your zone) and to guide you to the rider.\n\n'
          'While you are online, it is also used to find ride requests near you: your location is sent to Gora and shared with your rider during a ride — also when the app is minimised, while the "You\'re online" notification shows.\n\n'
          'When you are offline and the app is not on screen, your location is not used.':
      'ऐप खुला होने पर — ऑनलाइन हों या ऑफ़लाइन — Gora Captain आपकी लोकेशन से मैप पर आपको और आपका ज़ोन दिखाता है (ज़ोन पता करने के लिए यह Gora को भेजी जाती है) और आपको राइडर तक का रास्ता दिखाता है।\n\n'
          'ऑनलाइन होने पर इससे आपके पास की राइड रिक्वेस्ट भी ढूँढी जाती हैं: आपकी लोकेशन Gora को भेजी जाती है और राइड के दौरान राइडर को दिखती है — ऐप छोटा होने पर भी, जब तक "आप ऑनलाइन हैं" नोटिफिकेशन दिखता है।\n\n'
          'ऑफ़लाइन होने पर, जब ऐप स्क्रीन पर नहीं है, आपकी लोकेशन इस्तेमाल नहीं होती।',
  'On the next screen, choose "While using the app".': 'अगली स्क्रीन पर "ऐप इस्तेमाल करते समय" चुनें।',
  'Your phone may pause Gora Captain in the background to save battery, and then new ride requests do not ring while the screen is off.\n\n'
          'On the next screen, show all apps, tap Gora Captain and choose "Don\'t optimise" (or "Unrestricted").':
      'बैटरी बचाने के लिए आपका फ़ोन Gora Captain को बैकग्राउंड में रोक सकता है, तब स्क्रीन बंद होने पर नई राइड रिक्वेस्ट की घंटी नहीं बजती।\n\n'
          'अगली स्क्रीन पर सभी ऐप दिखाएँ, Gora Captain चुनें और "Don\'t optimise" (या "Unrestricted") चुनें।',
  'Open battery settings': 'बैटरी सेटिंग खोलें',
  'You are still offline: open Gora Captain and go online again.': 'आप अभी भी ऑफ़लाइन हैं: Gora Captain खोलें और फिर से ऑनलाइन जाएँ।',
  // ── 1.6.8 store readiness: camera access ──
  'Camera access is off': 'कैमरा की अनुमति बंद है',
  'Gora Captain cannot use the camera because camera access is turned off. Open Settings, tap Permissions → Camera and allow it, then try again.':
      'कैमरा की अनुमति बंद होने से Gora Captain कैमरा इस्तेमाल नहीं कर सकता। सेटिंग खोलें, Permissions → Camera पर जाकर अनुमति दें, फिर से कोशिश करें।',
  'Could not open the camera. Please try again.': 'कैमरा नहीं खुला। कृपया फिर से कोशिश करें।',
  'Could not open your photos. Please try again.': 'आपकी फ़ोटो नहीं खुलीं। कृपया फिर से कोशिश करें।',
  // ── Face consent (C6) ──
  'Before your face photo': 'आपकी चेहरे की फ़ोटो से पहले',
  'Please read this before the camera opens.': 'कैमरा खुलने से पहले इसे पढ़ लें।',
  'Your face photo': 'आपके चेहरे की फ़ोटो',
  'What we capture': 'हम क्या लेते हैं',
  'Why': 'क्यों',
  'How long we keep it': 'हम इसे कब तक रखते हैं',
  'A photo of your face, and a face template — numbers worked out from that photo on this phone that describe your face.':
      'आपके चेहरे की एक फ़ोटो, और एक फ़ेस टेम्पलेट — उसी फ़ोटो से इस फ़ोन पर निकाले गए अंक, जो आपके चेहरे की पहचान बताते हैं।',
  'To check that the person driving is the registered captain: now, and with occasional face checks during rides. The photo also becomes your profile photo, so riders can recognise you.':
      'यह जांचने के लिए कि गाड़ी चलाने वाला वही रजिस्टर्ड कैप्टन है: अभी, और राइड के दौरान कभी-कभी होने वाली फ़ेस जांच में। यह फ़ोटो आपकी प्रोफ़ाइल फ़ोटो भी बनती है, ताकि राइडर आपको पहचान सकें।',
  'Your face photo, face template and the photos from face checks are kept while your account is open, and deleted when your account is deleted. The template and face-check photos are seen only by Gora\'s team, never by riders.':
      'आपकी चेहरे की फ़ोटो, फ़ेस टेम्पलेट और फ़ेस जांच की फ़ोटो तब तक रखी जाती हैं जब तक आपका अकाउंट खुला है, और अकाउंट डिलीट होने पर हटा दी जाती हैं। टेम्पलेट और फ़ेस जांच की फ़ोटो सिर्फ़ Gora की टीम देखती है, राइडर कभी नहीं।',
  'I agree that Gora may capture and use my face photo and face template as described above.':
      'मैं सहमत हूँ कि Gora ऊपर बताए अनुसार मेरी चेहरे की फ़ोटो और फ़ेस टेम्पलेट ले और इस्तेमाल करे।',
  'Agree and continue': 'सहमत हूँ, आगे बढ़ें',
  // ── Legal links (C1) ──
  'The latest version is published on our website.': 'इसका नया संस्करण हमारी वेबसाइट पर है।',
  'Open {title}': '{title} खोलें',
  'Could not open {url}': '{url} नहीं खुल सका',
  'Could not open the store': 'स्टोर नहीं खुल सका',
  // ── Chat report / block (C3) ──
  'More': 'और',
  'Report': 'रिपोर्ट करें',
  'Block': 'ब्लॉक करें',
  'Unblock': 'अनब्लॉक करें',
  'Block messages': 'मैसेज ब्लॉक करें',
  'Unblock messages': 'मैसेज अनब्लॉक करें',
  'Block messages from this rider?': 'इस राइडर के मैसेज ब्लॉक करें?',
  'You will not see their messages or hear alerts for them during this ride. You can unblock at any time.':
      'इस राइड के दौरान आपको उनके मैसेज नहीं दिखेंगे और उनकी आवाज़ नहीं आएगी। आप कभी भी अनब्लॉक कर सकते हैं।',
  'You blocked messages from this rider for this ride.': 'आपने इस राइड के लिए इस राइडर के मैसेज ब्लॉक किए हैं।',
  'Report this chat': 'इस चैट की रिपोर्ट करें',
  "Gora's team will review the messages in this ride's chat.": 'Gora की टीम इस राइड की चैट के मैसेज देखेगी।',
  'Abusive language': 'गाली-गलौज',
  'Harassment': 'परेशान करना',
  'Spam': 'स्पैम',
  'Something else': 'कुछ और',
  'Add details (optional)': 'जानकारी जोड़ें (ज़रूरी नहीं)',
  'Send report': 'रिपोर्ट भेजें',
  'Report sent': 'रिपोर्ट भेज दी गई',
  "Report sent. Gora's team will review this chat.": 'रिपोर्ट भेज दी गई। Gora की टीम यह चैट देखेगी।',
  "Gora's team will review this chat. Do you also want to block messages from this rider for this ride?":
      'Gora की टीम यह चैट देखेगी। क्या आप इस राइड के लिए इस राइडर के मैसेज भी ब्लॉक करना चाहते हैं?',
  "You have already reported this chat. Gora's team will review it.": 'आप यह चैट पहले ही रिपोर्ट कर चुके हैं। Gora की टीम इसे देखेगी।',
  'Could not send the report. Please try again.': 'रिपोर्ट नहीं भेजी जा सकी। कृपया फिर से कोशिश करें।',
  // ── Account deletion (C5) ──
  'Your account will be deleted within {n} days. You can cancel before then.':
      'आपका अकाउंट {n} दिनों के अंदर डिलीट हो जाएगा। उससे पहले आप इसे रद्द कर सकते हैं।',
  'Until then you can withdraw the request from this screen. Records of your rides and payments are kept as the law requires.':
      'तब तक आप इसी स्क्रीन से रिक्वेस्ट वापस ले सकते हैं। आपकी राइड और पेमेंट के रिकॉर्ड क़ानून के अनुसार रखे जाते हैं।',
  'I understand my wallet balance of {amount} will be lost': 'मैं समझता/समझती हूँ कि मेरे वॉलेट का {amount} बैलेंस खत्म हो जाएगा',
  'Clear your dues of {amount} first; your request will be processed after that.':
      'पहले अपना {amount} बकाया चुकाएँ; उसके बाद आपकी रिक्वेस्ट पूरी की जाएगी।',
  'You have a ride in progress. Your request will be processed after it ends.':
      'आपकी एक राइड चल रही है। उसके खत्म होने के बाद आपकी रिक्वेस्ट पूरी की जाएगी।',
  'Your last deletion request was declined': 'आपकी पिछली डिलीट रिक्वेस्ट मना कर दी गई',
  'Deletion requested on {date}': '{date} को डिलीट की रिक्वेस्ट की गई',
  'Deletion requested': 'डिलीट की रिक्वेस्ट की गई',
  'Deletion requested. You can withdraw it until your account is deleted.':
      'डिलीट की रिक्वेस्ट हो गई। अकाउंट डिलीट होने तक आप इसे वापस ले सकते हैं।',
  'Your wallet has a balance. Tick the box to confirm it will be lost.':
      'आपके वॉलेट में बैलेंस है। यह खत्म हो जाएगा, इसकी पुष्टि के लिए बॉक्स पर टिक करें।',
  // ── Invoice / receipt (C2) ──
  'Receipt issued by': 'रसीद जारी करने वाले',
  'Download receipt': 'रसीद डाउनलोड करें',
  // ── SOS (C4) ──
  'Gora safety team has been alerted': 'Gora की सेफ़्टी टीम को अलर्ट कर दिया गया है',
  'Your SOS has been recorded. Call 112 now for immediate help.': 'आपका SOS दर्ज हो गया है। तुरंत मदद के लिए अभी 112 पर कॉल करें।',
  'Your live location will be sent to Gora with this alert. For immediate help, call 112.':
      'इस अलर्ट के साथ आपकी लाइव लोकेशन Gora को भेजी जाएगी। तुरंत मदद के लिए 112 पर कॉल करें।',
  'In an emergency, call 112 first. Press SOS to send Gora your live location.':
      'आपात स्थिति में पहले 112 पर कॉल करें। Gora को अपनी लाइव लोकेशन भेजने के लिए SOS दबाएँ।',
  'Call 112': '112 पर कॉल करें',
  'Call 112 now': 'अभी 112 पर कॉल करें',
  'Sending your SOS…': 'आपका SOS भेजा जा रहा है…',

  // ── Fix round s2 (driver 1.7.0) ──
  // C7 fake GPS / fix 2 location off
  'Turn off fake-location apps to receive rides': 'राइड पाने के लिए नकली लोकेशन वाले ऐप बंद करें',
  'Gora cannot use a fake location. Uninstall or switch off the app that changes your location.':
      'Gora नकली लोकेशन का इस्तेमाल नहीं कर सकता। जो ऐप आपकी लोकेशन बदलता है, उसे बंद करें या हटा दें।',
  'Fake location detected': 'नकली लोकेशन मिली',
  "Location is off — you won't get rides": 'लोकेशन बंद है — आपको राइड नहीं मिलेंगी',
  'Tap to turn on location': 'लोकेशन चालू करने के लिए टैप करें',
  'Turn on location to get ride requests again.': 'राइड रिक्वेस्ट फिर से पाने के लिए लोकेशन चालू करें।',
  // Fix 1 precise location
  'Turn on precise location': 'सटीक लोकेशन चालू करें',
  'Gora Captain needs your precise location. With "Approximate" location the map can be off by a kilometre or more, so ride requests would go to the wrong place and "Arrived" could not be marked. In Settings, open Location and turn on "Use precise location".':
      'Gora Captain को आपकी सटीक लोकेशन चाहिए। "अनुमानित" लोकेशन से नक्शा एक किलोमीटर या उससे ज़्यादा गलत हो सकता है, तो राइड रिक्वेस्ट गलत जगह जाएँगी और "पहुँच गए" मार्क नहीं हो पाएगा। सेटिंग में लोकेशन खोलें और "सटीक लोकेशन का इस्तेमाल करें" चालू करें।',
  // Fix 5 online restore
  "You're offline — tap GO": 'आप ऑफ़लाइन हैं — GO दबाएँ',
  // C6 active ride
  'Finish or cancel your current ride first': 'पहले अपनी मौजूदा राइड पूरी या कैंसिल करें',
  'You have a ride in progress': 'आपकी एक राइड चल रही है',
  // C8 expired documents
  'Documents expired': 'डॉक्यूमेंट की अवधि खत्म',
  'You can go online again once you upload the renewed documents and they are approved.':
      'नए डॉक्यूमेंट अपलोड होने और मंज़ूर होने के बाद आप फिर से ऑनलाइन जा सकते हैं।',
  'Expired on {date}': '{date} को अवधि खत्म हुई',
  'Update documents': 'डॉक्यूमेंट अपडेट करें',
  // Fix 9 no internet / load failed
  'No internet': 'इंटरनेट नहीं है',
  'Reconnecting… ride requests and updates resume once you are back online.':
      'फिर से जुड़ रहे हैं… इंटरनेट लौटते ही राइड रिक्वेस्ट और अपडेट फिर से आने लगेंगे।',
  'Check your internet and try again.': 'अपना इंटरनेट जाँचें और फिर से कोशिश करें।',
  // C1 face check at the pickup
  'This ride was given to another captain because the face check did not match':
      'चेहरा मेल नहीं खाया, इसलिए यह राइड किसी दूसरे कैप्टन को दे दी गई',
  'The face check took too long. Please try again.': 'फ़ेस चेक में बहुत देर हुई। कृपया फिर से कोशिश करें।',
  "Couldn't check your face right now. Check your internet and try again.":
      'अभी आपका चेहरा जाँचा नहीं जा सका। अपना इंटरनेट जाँचें और फिर से कोशिश करें।',
  'Verify your face to start this ride': 'यह राइड शुरू करने के लिए अपना चेहरा वेरिफ़ाई करें',
  'A quick photo at the pickup confirms you are the captain on this ride. The OTP opens after it.':
      'पिकअप पर एक फ़ोटो से पक्का होता है कि इस राइड के कैप्टन आप ही हैं। उसके बाद OTP खुलेगा।',
  'Look straight at the camera to start this ride': 'यह राइड शुरू करने के लिए सीधे कैमरे की ओर देखें',
  // C3 start only at the pickup
  'Reach the pickup point first ({d} away)': 'पहले पिकअप पॉइंट पर पहुँचें ({d} दूर)',
  'Reach the pickup point first': 'पहले पिकअप पॉइंट पर पहुँचें',
  // C9 cash not paid
  "Rider didn't pay cash?": 'राइडर ने कैश नहीं दिया?',
  'Reported. Our team will contact you.': 'रिपोर्ट हो गई। हमारी टीम आपसे संपर्क करेगी।',
  'Already reported. Our team will contact you.': 'पहले ही रिपोर्ट हो चुकी है। हमारी टीम आपसे संपर्क करेगी।',
  'Report unpaid cash?': 'कैश न मिलने की रिपोर्ट करें?',
  'Report this only if the rider left without paying the cash fare. Our team will look into it and contact you. Nothing is charged or paid now.':
      'यह रिपोर्ट तभी करें जब राइडर कैश किराया दिए बिना चला गया हो। हमारी टीम इसकी जाँच करके आपसे संपर्क करेगी। अभी न कुछ काटा जाएगा, न दिया जाएगा।',
  // ── Lost item (a rider's report on a past ride) ──
  'Lost item': 'छूटा हुआ सामान',
  'Lost item report': 'छूटे सामान की रिपोर्ट',
  '{name} may have left this in your vehicle:': '{name} का यह सामान शायद आपकी गाड़ी में छूट गया है:',
  'Reported {when}': 'रिपोर्ट किया: {when}',
  'Waiting for your answer': 'आपके जवाब का इंतज़ार',
  'You found it': 'आपको मिल गया',
  'Not in your vehicle': 'आपकी गाड़ी में नहीं',
  'Please check your vehicle and answer.': 'कृपया अपनी गाड़ी में देखें और जवाब दें।',
  'Note for the rider (optional)': 'राइडर के लिए नोट (ज़रूरी नहीं)',
  'e.g. Found it under the back seat': 'जैसे: पीछे की सीट के नीचे मिला',
  'I found it': 'मुझे मिल गया',
  'Not in my vehicle': 'मेरी गाड़ी में नहीं है',
  'You said you found it.': 'आपने बताया कि सामान मिल गया।',
  'You said it was not in your vehicle.': 'आपने बताया कि सामान आपकी गाड़ी में नहीं है।',
  'Your note: {note}': 'आपका नोट: {note}',
  'Change answer': 'जवाब बदलें',
  'This report is closed.': 'यह रिपोर्ट बंद हो चुकी है।',
  'Gora support will help return the item. Phone numbers are not shared.':
      'सामान लौटाने में Gora सपोर्ट मदद करेगा। फ़ोन नंबर किसी को नहीं दिखाए जाते।',
  'Thanks! We have told the rider you found it.': 'धन्यवाद! हमने राइडर को बता दिया है कि सामान मिल गया।',
  'Thanks. We have told the rider.': 'धन्यवाद। हमने राइडर को बता दिया है।',
  'There is no lost item report for this ride.': 'इस राइड पर छूटे सामान की कोई रिपोर्ट नहीं है।',
  'This report is closed. Contact support if you need help.': 'यह रिपोर्ट बंद हो चुकी है। मदद चाहिए तो सपोर्ट से संपर्क करें।',
  'Please keep the note under 300 characters.': 'कृपया नोट 300 अक्षरों से छोटा रखें।',
  'Please choose an answer.': 'कृपया एक जवाब चुनें।',
  'Too many answers. Please wait a few minutes.': 'बहुत ज़्यादा जवाब भेजे गए। कृपया कुछ मिनट रुकें।',
  'Could not send your answer. Please try again.': 'आपका जवाब नहीं भेजा जा सका। कृपया फिर से कोशिश करें।',
  'Could not load the report. Check your internet and try again.': 'रिपोर्ट लोड नहीं हुई। इंटरनेट चेक करें और फिर कोशिश करें।',
};
