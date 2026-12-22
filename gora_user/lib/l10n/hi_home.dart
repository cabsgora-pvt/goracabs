/// Hindi strings: Home, search/booking, popular places, wallet, invoice, rental. See strings_hi.dart.
///
/// Keys already in hiCore / hiAccount / hiRide are used from there and not
/// repeated here — this map is merged last, so a repeat would override their
/// wording on their screens. From those maps, these screens use e.g. Cancel,
/// OK, Retry, Other, Rental, Profile (hiAccount) and Now, Back, Searching…,
/// Confirm Location, Wallet, Cash, Drop, Distance, the month names, the ride
/// statuses, the receipt totals and the shared fare lines (hiRide).
const Map<String, String> hiHome = {
  // ── Home: map, location banner, search ──
  'Locating…': 'लोकेशन ढूँढ रहे हैं…',
  'Location (GPS) is off': 'लोकेशन (GPS) बंद है',
  'Location permission is off': 'लोकेशन की अनुमति बंद है',
  'Turn on location to find vehicles near you — or just type your pickup address.':
      'आस-पास की गाड़ियाँ देखने के लिए लोकेशन चालू करें — या बस अपना पिकअप पता लिखें।',
  'Allow location to set your pickup automatically — or just type your pickup address.':
      'पिकअप अपने-आप सेट करने के लिए लोकेशन की अनुमति दें — या बस अपना पिकअप पता लिखें।',
  'Type pickup': 'पिकअप लिखें',
  'Open settings': 'सेटिंग्स खोलें',
  'Ride in progress': 'राइड चल रही है',
  'You already have an active ride. Please complete or cancel it before booking a new one.':
      'आपकी एक राइड पहले से चल रही है। नई राइड बुक करने से पहले उसे पूरा या रद्द करें।',
  'Your account has been deleted. You have been signed out.':
      'आपका अकाउंट डिलीट हो गया है। आपको साइन आउट कर दिया गया है।',
  'Home': 'होम',
  'Save as favourite': 'पसंदीदा में सेव करें',
  'Services': 'सेवाएँ',
  'Where to?': 'कहाँ जाना है?',
  // The app-open popup's button when the admin left its text empty (its
  // close button and "Could not open the page" come from hiRide / hiAccount).
  'Know more': 'और जानें',

  // ── Saved places (the stored labels stay English; these are for display) ──
  'Saved place: Home': 'घर',
  'Saved place: Work': 'काम',
  'Saved place: Office': 'ऑफ़िस',
  'Saved place: Other': 'अन्य',
  'Saved place: Others': 'अन्य',
  'Add {place}': '{place} जोड़ें',
  'Remove saved {place}?': 'सेव किया गया {place} हटाएँ?',
  "Couldn't find the saved {place} address. Move the map to it and save it again.":
      'सेव किया गया {place} का पता नहीं मिला। मैप को उस जगह पर ले जाएँ और फिर से सेव करें।',
  'Save again': 'फिर से सेव करें',
  'Wait for the address to load, then save it.': 'पता लोड होने दें, फिर सेव करें।',
  'Save location as': 'इस नाम से सेव करें',
  'Replaces your saved {place}: {address}': 'आपका सेव किया गया {place} बदलेगा: {address}',
  'Save': 'सेव करें',
  'Saved as {place}': '{place} के नाम से सेव है',
  'Save place': 'जगह सेव करें',

  // ── Active ride banner ──
  'Finding your driver…': 'आपके लिए ड्राइवर ढूँढ रहे हैं…',
  'Active ride': 'चालू राइड',
  'Hire Driver': 'ड्राइवर बुकिंग',
  'Live': 'लाइव',

  // ── Service tiles, offers, footer ──
  '{service} service coming soon!': '{service} सेवा जल्द आ रही है!',
  'Inquiry': 'पूछताछ',
  'Offers for you': 'आपके लिए ऑफ़र',
  'Made for India': 'भारत के लिए बना',
  'Crafted in Rajasthan': 'राजस्थान में तैयार',

  // ── Account tab ──
  'Guest': 'मेहमान',
  'MY ACCOUNT': 'मेरा अकाउंट',
  'Edit Profile': 'प्रोफ़ाइल बदलें',
  'Logout': 'लॉग आउट',
  'Logout?': 'लॉग आउट करें?',
  'Are you sure you want to logout?': 'क्या आप सच में लॉग आउट करना चाहते हैं?',

  // ── Popular places ──
  'Popular places near you': 'आपके आस-पास की मशहूर जगहें',
  'Book a ride to {place}': '{place} के लिए राइड बुक करें',
  '{km} km away': '{km} किमी दूर',
  'View more': 'और देखें',

  // ── Recent places (remove; "Remove" and "More options" come from hiRide) ──
  'Removed from recent places': 'हाल की जगहों से हटा दिया',
  'Undo': 'वापस लाएँ',

  // ── Taxi booking: plan your ride ──
  'Pinned location': 'पिन की गई लोकेशन',
  'Selected location': 'चुनी गई लोकेशन',
  'Selected Location': 'चुनी गई लोकेशन',
  'Could not load that place. Please try again.': 'यह जगह लोड नहीं हो सकी। कृपया फिर से कोशिश करें।',
  'Enable GPS / location permission to use this': 'इसके लिए GPS / लोकेशन की अनुमति चालू करें',
  'Could not get your location. Check GPS/location permission.':
      'आपकी लोकेशन नहीं मिल सकी। GPS / लोकेशन की अनुमति जाँचें।',
  'Search pickup location': 'पिकअप लोकेशन खोजें',
  'Plan your ride': 'अपनी राइड प्लान करें',
  'Add stop': 'स्टॉप जोड़ें',
  'Add stop {n} (address)': 'स्टॉप {n} जोड़ें (पता)',
  'Set location on map': 'मैप पर लोकेशन चुनें',
  'No places found — try another name': 'कोई जगह नहीं मिली — दूसरा नाम आज़माएँ',
  'Too many searches, try again in a moment': 'बहुत ज़्यादा खोज हो गई, थोड़ी देर में फिर कोशिश करें',
  "Couldn't search right now. Check your connection.": 'अभी खोज नहीं हो सकी। अपना इंटरनेट जाँचें।',
  'Search for your destination': 'अपनी मंज़िल खोजें',
  'Type to see Google suggestions': 'Google के सुझाव देखने के लिए लिखें',
  "Couldn't find that pickup. Pick it from the suggestions.": 'यह पिकअप नहीं मिला। सुझावों में से चुनें।',
  'Please enter your destination': 'कृपया अपनी मंज़िल डालें',
  "Couldn't find that place. Pick from the suggestions.": 'यह जगह नहीं मिली। सुझावों में से चुनें।',
  'Search for a place': 'कोई जगह खोजें',
  'Use current location': 'मौजूदा लोकेशन इस्तेमाल करें',
  'Pick up from where you are now': 'जहाँ आप अभी हैं, वहीं से पिकअप',

  // ── Taxi booking: vehicles, confirm ──
  'Quick Rides': 'तेज़ राइड',
  'Luxury': 'लग्ज़री',
  'Luxury Sedan': 'लग्ज़री सेडान',
  'Price updated: {name} is now {price}': 'किराया बदला: {name} अब {price} है',
  'Price updated': 'किराया बदला',
  'this city': 'इस शहर',
  'Out of City': 'शहर से बाहर',
  "Your destination is outside the {zone} zone. Local taxi rides aren't available across cities — please switch to Outstation (Intercity) ride.":
      'आपकी मंज़िल {zone} ज़ोन से बाहर है। लोकल टैक्सी दूसरे शहर नहीं जाती — कृपया आउटस्टेशन (इंटरसिटी) राइड चुनें।',
  'Switch to Outstation': 'आउटस्टेशन चुनें',
  'Pickup (drag to adjust)': 'पिकअप (खिसकाकर ठीक करें)',
  'Confirm pickup': 'पिकअप कन्फ़र्म करें',
  'Double check your pickup point — press and hold the green pin, then drag to adjust.':
      'अपना पिकअप पॉइंट जाँच लें — हरे पिन को दबाकर रखें, फिर खिसकाकर ठीक करें।',
  'Choose a ride': 'राइड चुनें',
  'Confirm Pickup': 'पिकअप कन्फ़र्म करें',
  'Choose {vehicle}': '{vehicle} चुनें',
  'Change': 'बदलें',
  '{time} away': '{time} दूर',
  '{time} away · Drop {clock}': '{time} दूर · ड्रॉप {clock}',
  'No driver nearby': 'आस-पास कोई ड्राइवर नहीं',
  'Confirm your ride': 'अपनी राइड कन्फ़र्म करें',
  '(₹{n} tip added)': '(₹{n} टिप जोड़ी गई)',
  '(Tap to see breakdown)': '(ब्योरा देखने के लिए टैप करें)',
  'Add Tip': 'टिप जोड़ें',
  'Support your driver by adding a tip': 'टिप देकर अपने ड्राइवर का हौसला बढ़ाएँ',
  'Prefer a female driver': 'महिला ड्राइवर को प्राथमिकता दें',
  "We'll try to match you with one nearby — if none are free, your next-best driver is offered instead.":
      'हम आस-पास की किसी महिला ड्राइवर से मिलाने की कोशिश करेंगे — कोई खाली न हो तो अगला सबसे अच्छा ड्राइवर मिलेगा।',
  'Confirm with ₹{n} Tip': '₹{n} टिप के साथ कन्फ़र्म करें',
  'Confirm Ride': 'राइड कन्फ़र्म करें',

  // ── Wallet ──
  'Money added': 'पैसे जोड़े गए',
  'Ride payment': 'राइड का भुगतान',
  'Adjusted by Gora': 'गोरा ने बदलाव किया',
  'Refund': 'रिफ़ंड',
  'Cashback': 'कैशबैक',
  'Parcel cash on delivery': 'पार्सल कैश ऑन डिलीवरी',
  'Added': 'जोड़े गए',
  'Adjustments': 'बदलाव',
  'Refunds': 'रिफ़ंड',
  'Parcel COD': 'पार्सल COD',
  'Referral reward': 'रेफ़रल इनाम',
  'Referral rewards': 'रेफ़रल इनाम',
  'Cancellation fees': 'रद्द करने के शुल्क',
  'Min ₹{min} · Max ₹{max}': 'कम से कम ₹{min} · ज़्यादा से ज़्यादा ₹{max}',
  'Enter an amount': 'राशि डालें',
  'Enter a valid amount': 'सही राशि डालें',
  'Minimum top-up is ₹{n}': 'कम से कम ₹{n} जोड़ने होंगे',
  'Maximum top-up is ₹{n}': 'एक बार में ज़्यादा से ज़्यादा ₹{n} जोड़ सकते हैं',
  'My Wallet': 'मेरा वॉलेट',
  'Transactions': 'लेन-देन',
  '1 entry': '1 एंट्री',
  '{n} entries': '{n} एंट्री',
  'No transactions yet': 'अभी कोई लेन-देन नहीं है',
  'No transactions of this kind': 'इस तरह का कोई लेन-देन नहीं है',
  'Money added, ride payments and refunds show here': 'जोड़े गए पैसे, राइड के भुगतान और रिफ़ंड यहाँ दिखेंगे',
  'GORA WALLET': 'गोरा वॉलेट',
  'Available Balance': 'उपलब्ध बैलेंस',
  'Use it to pay for rides, rentals and parcels': 'इससे राइड, रेंटल और पार्सल का भुगतान करें',
  'Add Money': 'पैसे जोड़ें',
  "Couldn't load your wallet": 'आपका वॉलेट लोड नहीं हो सका',
  'Credited': 'जमा हुए',
  'Debited': 'कटे',
  'Bal {amount}': 'बैलेंस {amount}',
  'Debit / Credit card': 'डेबिट / क्रेडिट कार्ड',
  'Net banking': 'नेट बैंकिंग',
  'Wallets': 'वॉलेट',
  'GPay, PhonePe, Paytm or any UPI app': 'GPay, PhonePe, Paytm या कोई भी UPI ऐप',
  'All major banks': 'सभी बड़े बैंक',
  'Mobile wallets': 'मोबाइल वॉलेट',
  'Online payment isn’t set up yet, so money can’t be added to the wallet right now. You can still pay for rides in cash.':
      'ऑनलाइन भुगतान अभी चालू नहीं है, इसलिए अभी वॉलेट में पैसे नहीं जोड़े जा सकते। आप राइड का भुगतान कैश में कर सकते हैं।',
  'Couldn’t reach Gora to start the payment. Check your connection and try again.':
      'भुगतान शुरू करने के लिए गोरा से कनेक्ट नहीं हो सका। अपना इंटरनेट जाँचें और फिर से कोशिश करें।',
  '₹{n} added to wallet': 'वॉलेट में ₹{n} जुड़ गए',
  'Failed to add money': 'पैसे नहीं जोड़े जा सके',
  'Add Money to Wallet': 'वॉलेट में पैसे जोड़ें',
  'SELECT AMOUNT': 'राशि चुनें',
  'Enter custom amount': 'अपनी राशि डालें',
  'Checking payment options…': 'भुगतान के तरीके देख रहे हैं…',
  'Online payment isn’t set up yet': 'ऑनलाइन भुगतान अभी चालू नहीं है',
  'Money can’t be added to the wallet right now. You can still pay for rides in cash.':
      'अभी वॉलेट में पैसे नहीं जोड़े जा सकते। आप राइड का भुगतान कैश में कर सकते हैं।',
  'Couldn’t load payment options': 'भुगतान के तरीके लोड नहीं हो सके',
  'Check your connection and try again.': 'अपना इंटरनेट जाँचें और फिर से कोशिश करें।',
  'PAY USING': 'इससे भुगतान करें',
  'Add ₹{n}': '₹{n} जोड़ें',
  // Wallet hub: tabs, quick add, empty states, how it works.
  'Spent': 'खर्च',
  'Proceed': 'आगे बढ़ें',
  'No money added yet': 'अभी तक कोई पैसा नहीं जोड़ा गया',
  'No payments yet': 'अभी तक कोई भुगतान नहीं हुआ',
  'No refunds yet': 'अभी तक कोई रिफ़ंड नहीं आया',
  'How the Gora wallet works': 'गोरा वॉलेट कैसे काम करता है',
  'How do I add money?': 'पैसे कैसे जोड़ें?',
  'Tap Add Money or one of the quick amounts, choose UPI, card, net banking or a wallet, and pay. The money shows in your balance as soon as the payment is confirmed.':
      '"पैसे जोड़ें" या कोई झटपट राशि पर टैप करें, UPI, कार्ड, नेट बैंकिंग या वॉलेट चुनें और भुगतान करें। भुगतान पक्का होते ही पैसे आपके बैलेंस में दिखेंगे।',
  'How do I pay with my wallet?': 'वॉलेट से भुगतान कैसे करें?',
  'Choose Wallet as the payment method when you book. For most trips the fare is taken from your balance when the trip ends.':
      'बुकिंग करते समय भुगतान के तरीके में "वॉलेट" चुनें। ज़्यादातर यात्राओं में किराया यात्रा खत्म होने पर आपके बैलेंस से कटता है।',
  'How do refunds work?': 'रिफ़ंड कैसे मिलता है?',
  'When a trip you paid for is cancelled, or you paid more than the fare, the money comes back to your Gora wallet. You will find it under Refunds.':
      'जिस यात्रा का भुगतान किया था वह रद्द हो जाए, या किराये से ज़्यादा भुगतान हो जाए, तो पैसे आपके गोरा वॉलेट में वापस आ जाते हैं। ये आपको "रिफ़ंड" में दिखेंगे।',
  'Paid, but the money is not in your wallet?': 'भुगतान किया, पर पैसे वॉलेट में नहीं आए?',
  'Pull down on this page to refresh. If it is still missing after a few minutes, raise a ticket in Help & Support with the payment details.':
      'इस पेज को नीचे खींचकर रिफ़्रेश करें। कुछ मिनट बाद भी पैसे न दिखें, तो मदद और सपोर्ट में भुगतान की जानकारी के साथ टिकट बनाएँ।',

  // ── Payment method picker ──
  'Online (UPI / Card)': 'ऑनलाइन (UPI / कार्ड)',

  // ── Rental ──
  'Choose a date and a time for your rental, or pick Now to start right away.':
      'रेंटल के लिए तारीख़ और समय चुनें, या तुरंत शुरू करने के लिए "अभी" चुनें।',
  'Choose a date for your rental.': 'रेंटल के लिए तारीख़ चुनें।',
  'Choose a time for your rental.': 'रेंटल के लिए समय चुनें।',
  'That time has already passed. Pick a later time, or choose Now to start right away.':
      'यह समय निकल चुका है। बाद का समय चुनें, या तुरंत शुरू करने के लिए "अभी" चुनें।',
  'Schedule at least {n} minutes ahead, or choose Now to start right away.':
      'कम से कम {n} मिनट बाद का समय चुनें, या तुरंत शुरू करने के लिए "अभी" चुनें।',
  'Location needed to load packages': 'पैकेज देखने के लिए लोकेशन चाहिए',
  'No packages available': 'कोई पैकेज उपलब्ध नहीं है',
  'No rental packages configured': 'अभी कोई रेंटल पैकेज नहीं है',
  'Choose a pickup point and a package first': 'पहले पिकअप पॉइंट और पैकेज चुनें',
  '{n} Hours': '{n} घंटे',
  'Rent by the hour': 'घंटे के हिसाब से गाड़ी लें',
  'One car and driver for as long as you need': 'जितनी देर चाहिए, गाड़ी और ड्राइवर आपके साथ',
  'Enter pickup location': 'पिकअप लोकेशन डालें',
  'No destination needed — go anywhere within your package': 'मंज़िल बताने की ज़रूरत नहीं — पैकेज में कहीं भी जाएँ',
  'Driver comes right away': 'ड्राइवर तुरंत आएँगे',
  'Pick a date & time': 'तारीख़ और समय चुनें',
  'Select Date': 'तारीख़ चुनें',
  'Select Time': 'समय चुनें',
  'At least {n} minutes from now': 'अभी से कम से कम {n} मिनट बाद',
  'Select Package': 'पैकेज चुनें',
  'Select Hours': 'घंटे चुनें',
  '{km} km included': '{km} किमी शामिल',
  'Package duration': 'पैकेज का समय',
  'Package Benefits': 'पैकेज के फ़ायदे',
  'Unlimited stops within package': 'पैकेज में जितने चाहें स्टॉप',
  'Fixed pricing, no surge': 'तय किराया, कोई सर्ज नहीं',
  'Extra km charges apply beyond limit': 'लिमिट से ज़्यादा किमी पर अतिरिक्त शुल्क',
  'Extra hour charges apply beyond limit': 'लिमिट से ज़्यादा घंटों पर अतिरिक्त शुल्क',
  'Book Package · ₹{n}': 'पैकेज बुक करें · ₹{n}',
  'Book Package': 'पैकेज बुक करें',
  'Pick pickup location': 'पिकअप लोकेशन चुनें',
  'Pick drop location': 'ड्रॉप लोकेशन चुनें',
  '1 package': '1 पैकेज',
  '{n} packages': '{n} पैकेज',
  'Starting now': 'अभी से शुरू',
  'Confirm your rental': 'अपना रेंटल कन्फ़र्म करें',
  '{n} seats': '{n} सीटें',
  'No fixed destination · tell your driver as you go': 'कोई तय मंज़िल नहीं · चलते-चलते ड्राइवर को बताएँ',
  'Pickup Date & Time': 'पिकअप की तारीख़ और समय',
  'Package Details': 'पैकेज की जानकारी',
  'Distance Included': 'शामिल दूरी',
  'Extra hour rate': 'अतिरिक्त घंटे का रेट',
  'Extra km rate': 'अतिरिक्त किमी का रेट',
  '₹{n}/km': '₹{n}/किमी',
  'Total Package Price': 'पैकेज का कुल किराया',
  'Make as many stops as you need': 'जितने चाहें उतने स्टॉप लें',
  'Price locked at booking time': 'बुकिंग के समय किराया तय',
  'Professional driver': 'प्रोफ़ेशनल ड्राइवर',
  'Verified and experienced pilot': 'वेरिफ़ाइड और अनुभवी ड्राइवर',
  'AC vehicle': 'AC गाड़ी',
  'Comfortable air-conditioned ride': 'आरामदायक AC सफ़र',
  'Extra km charges': 'अतिरिक्त किमी का शुल्क',
  'Beyond {limit}: ₹{rate}/km': '{limit} से ज़्यादा: ₹{rate}/किमी',
  'Extra time charges': 'अतिरिक्त समय का शुल्क',
  'Beyond {limit}: ₹{rate}/hr': '{limit} से ज़्यादा: ₹{rate}/घंटा',

  // ── Invoice (the screen and the shared text; the PDF stays English) ──
  'Total Amount': 'कुल राशि',
  'Parcel Delivery': 'पार्सल डिलीवरी',
  'Driver only': 'सिर्फ़ ड्राइवर',
  'Coupon ({code})': 'कूपन ({code})',
  'incl. coupon': 'कूपन शामिल',
  'incl. coupon ({code})': 'कूपन शामिल ({code})',
  'incl. extra hours': 'अतिरिक्त घंटे शामिल',
  'incl. extra km': 'अतिरिक्त किमी शामिल',
  'incl. night charge': 'रात का शुल्क शामिल',
  'incl. night halt': 'रात रुकने का शुल्क शामिल',
  'incl. empty return': 'खाली वापसी शुल्क शामिल',
  'incl. food allowance': 'खाने का भत्ता शामिल',
  'incl. overnight stay': 'रात भर रुकना शामिल',
  'Could not create the invoice PDF. Please try again.': 'इनवॉइस PDF नहीं बन सका। कृपया फिर से कोशिश करें।',
  'Gora Cabs — {service} invoice': 'गोरा कैब्स — {service} इनवॉइस',
  'Invoice no: {no}': 'इनवॉइस नंबर: {no}',
  'Date: {date}': 'तारीख़: {date}',
  'Rider: {name}': 'राइडर: {name}',
  'Vehicle: {vehicle}': 'गाड़ी: {vehicle}',
  'Distance: {km} km': 'दूरी: {km} किमी',
  'Stop {n}: {address}': 'स्टॉप {n}: {address}',
  'Payment: {payment}': 'भुगतान: {payment}',
  'Download PDF': 'PDF डाउनलोड करें',
  'Share invoice': 'इनवॉइस शेयर करें',
  'Your Gora Cabs invoice': 'आपका गोरा कैब्स इनवॉइस',
  'Gora-Cabs Invoice · {service}': 'गोरा कैब्स इनवॉइस · {service}',
  'Details of ECO under GST:': 'GST के तहत ECO की जानकारी:',
  'Preparing PDF…': 'PDF बन रहा है…',

  // ── Outstation fare lines (utils/fare_lines.dart) ──
  'Fare for {km} km @ ₹{rate}/km': '{km} किमी का किराया @ ₹{rate}/किमी',
  'Driving time ({h} hr × ₹{rate}/hr)': 'ड्राइविंग समय ({h} घंटे × ₹{rate}/घंटा)',
  'Empty return ({p}%)': 'खाली वापसी शुल्क ({p}%)',
  'Night halt ({n} nights)': 'रात रुकने का शुल्क ({n} रातें)',
  'Driver allowance ({n} days)': 'ड्राइवर भत्ता ({n} दिन)',

  // ── Taxi booking: one confirm step (pickup + ride + payment), same place ──
  'Book {vehicle}': '{vehicle} बुक करें',
  "Pickup and drop can't be the same place": 'पिकअप और ड्रॉप एक ही जगह नहीं हो सकते',
  'Change drop': 'ड्रॉप बदलें',

  // ── Rider fixes, Dec 2026: set pickup, fares, logout, location ──
  'You have a ride in progress. Finish or cancel it before you log out.':
      'आपकी एक राइड चल रही है। लॉग आउट करने से पहले उसे पूरा या रद्द करें।',
  'Logging out…': 'लॉग आउट हो रहा है…',
  'Set your pickup first: use your current location or search for it.':
      'पहले अपना पिकअप चुनें: अपनी मौजूदा लोकेशन इस्तेमाल करें या उसे खोजें।',
  'Getting fares…': 'किराया पता किया जा रहा है…',
  'Set your pickup': 'अपना पिकअप चुनें',
  "We couldn't find where you are. Turn on location, or search for your pickup.":
      'हम आपकी लोकेशन नहीं ढूँढ सके। लोकेशन चालू करें, या अपना पिकअप खोजें।',
  'Search pickup': 'पिकअप खोजें',
  'Rides are not available here right now.': 'यहाँ अभी राइड उपलब्ध नहीं हैं।',
  'No rides are available here right now.': 'यहाँ अभी कोई राइड उपलब्ध नहीं है।',
  'Service not available here': 'यहाँ यह सेवा उपलब्ध नहीं है',
  'Turn on location': 'लोकेशन चालू करें',
  'Allow location access': 'लोकेशन की अनुमति दें',
  "Your phone's location is off. Gora needs it to set your pickup and show drivers near you.":
      'आपके फ़ोन की लोकेशन बंद है। आपका पिकअप सेट करने और पास के ड्राइवर दिखाने के लिए गोरा को इसकी ज़रूरत है।',
  'Location access for Gora is turned off. Allow it in Settings to set your pickup automatically.':
      'गोरा के लिए लोकेशन की अनुमति बंद है। पिकअप अपने-आप सेट करने के लिए सेटिंग्स में इसकी अनुमति दें।',
  // Receipt when the trip is not a tax invoice (v1.7.9)
  'Receipt':
      'रसीद',
  'Gora-Cabs Receipt · {service}':
      'Gora-Cabs रसीद · {service}',
  'Gora Cabs — {service} receipt':
      'Gora Cabs — {service} रसीद',
  'Receipt no: {no}':
      'रसीद नंबर: {no}',
  // A trip booked for later, on home (v1.8.0)
  'Upcoming trip':
      'आने वाली यात्रा',
  'Upcoming trip · {when}':
      'आने वाली यात्रा · {when}',
  // Taxi with stops: the fare is quoted with the stops (review 2026-12-22)
  'Could not get the fare for your stops. Check your connection and try again.':
      'आपके स्टॉप के साथ किराया नहीं मिल सका। अपना इंटरनेट जाँचें और फिर से कोशिश करें।',
};
