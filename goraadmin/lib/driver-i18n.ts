// ─────────────────────────────────────────────────────────────────────────────
// Captain (driver) push texts in the captain's language (2026-12-22).
//
// The captain app tells the server its language with POST
// /api/auth/driver/fcm-token { token?, language } (Driver.appLanguage). Every
// driver-facing push title / body is written through dt() from DRIVER_TEXTS,
// either by pushToDriver (lib/push: a message built with driverMsg() is
// rendered in the driver's language when it is sent) or, where the same text
// also goes into the captain's Notifications feed, by the caller with
// driverLangOf() first.
//
// All seven languages are filled in (gu / mr / pa / bn / raj added
// 2026-12-22); a missing text falls back to English (same keys, same
// {placeholders} in every language). Driver
// English says "ride", never "trip". Values that come from elsewhere (a
// rider's name or message, an admin's reason, a document's name set by the
// admin, an address, a number plate) are inserted as they are.
// ─────────────────────────────────────────────────────────────────────────────

export const DRIVER_LANGS = ['en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj'] as const
export type DriverLang = typeof DRIVER_LANGS[number]

/** A language code from the app, or null when it is not one we know. */
export function cleanDriverLang(v: any): DriverLang | null {
  const s = typeof v === 'string' ? v.trim().toLowerCase() : ''
  return (DRIVER_LANGS as readonly string[]).includes(s) ? (s as DriverLang) : null
}

type Entry = { en: string } & Partial<Record<Exclude<DriverLang, 'en'>, string>>

export const DRIVER_TEXTS = {
  // Someone else's words (a rider's name or message), sent as they are.
  'raw': { en: '{text}' },
  // Dispatch offer (data-only push; the app may show it)
  'offer.title': { en: 'New ride request', hi: 'नई राइड रिक्वेस्ट', gu: 'નવી રાઇડ રિક્વેસ્ટ', mr: 'नवीन राइड विनंती', pa: 'ਨਵੀਂ ਰਾਈਡ ਬੇਨਤੀ', bn: 'নতুন রাইড রিকোয়েস্ট', raj: 'नुवीं राइड रिक्वेस्ट' },
  'offer.body': { en: '{min} min away · {pickup}', hi: '{min} मिनट दूर · {pickup}', gu: '{min} મિનિટ દૂર · {pickup}', mr: '{min} मिनिटे दूर · {pickup}', pa: '{min} ਮਿੰਟ ਦੂਰ · {pickup}', bn: '{min} মিনিট দূরে · {pickup}', raj: '{min} मिनट दूर · {pickup}' },
  'offer.pickupNearby': { en: 'Pickup nearby', hi: 'पिकअप पास में', gu: 'પિકઅપ નજીકમાં', mr: 'पिकअप जवळ', pa: 'ਪਿਕਅੱਪ ਨੇੜੇ', bn: 'পিকআপ কাছেই', raj: 'पिकअप नैड़ै' },
  // RideCheck
  'check.title': { en: 'Are you OK?', hi: 'क्या आप ठीक हैं?', gu: 'શું તમે ઠીક છો?', mr: 'तुम्ही ठीक आहात का?', pa: 'ਕੀ ਤੁਸੀਂ ਠੀਕ ਹੋ?', bn: 'আপনি ঠিক আছেন?', raj: 'थे ठीक हो?' },
  'check.deviation': { en: 'You seem to be off the route of this ride. Tap to tell us you are OK.', hi: 'लगता है आप इस राइड के रास्ते से हट गए हैं। ठीक हैं तो टैप करके बताएं।', gu: 'લાગે છે તમે આ રાઇડના રસ્તા પરથી હટી ગયા છો. ઠીક હો તો ટૅપ કરીને જણાવો.', mr: 'तुम्ही या राइडच्या मार्गापासून दूर गेल्यासारखे दिसते. ठीक असाल तर टॅप करून कळवा.', pa: 'ਲੱਗਦਾ ਹੈ ਤੁਸੀਂ ਇਸ ਰਾਈਡ ਦੇ ਰਸਤੇ ਤੋਂ ਹਟ ਗਏ ਹੋ। ਠੀਕ ਹੋ ਤਾਂ ਟੈਪ ਕਰਕੇ ਦੱਸੋ।', bn: 'মনে হচ্ছে আপনি এই রাইডের রাস্তা থেকে সরে গেছেন। ঠিক থাকলে ট্যাপ করে জানান।', raj: 'लागै है थे इण राइड रै रस्तै सूं हटग्या हो। ठीक हो तो टैप कर नै बतावो।' },
  'check.longStop': { en: 'You have been stopped for a while on this ride. Tap to tell us you are OK.', hi: 'इस राइड पर आप काफ़ी देर से रुके हुए हैं। ठीक हैं तो टैप करके बताएं।', gu: 'આ રાઇડમાં તમે ઘણી વારથી રોકાયેલા છો. ઠીક હો તો ટૅપ કરીને જણાવો.', mr: 'या राइडवर तुम्ही बराच वेळ थांबलेले आहात. ठीक असाल तर टॅप करून कळवा.', pa: 'ਇਸ ਰਾਈਡ ਦੌਰਾਨ ਤੁਸੀਂ ਕਾਫ਼ੀ ਦੇਰ ਤੋਂ ਰੁਕੇ ਹੋਏ ਹੋ। ਠੀਕ ਹੋ ਤਾਂ ਟੈਪ ਕਰਕੇ ਦੱਸੋ।', bn: 'এই রাইডে আপনি অনেকক্ষণ থেমে আছেন। ঠিক থাকলে ট্যাপ করে জানান।', raj: 'इण राइड पर थे घणी देर सूं रुक्योड़ा हो। ठीक हो तो टैप कर नै बतावो।' },
  // Cancels
  'cancel.title': { en: 'Ride cancelled', hi: 'राइड कैंसिल हो गई', gu: 'રાઇડ કેન્સલ થઈ', mr: 'राइड रद्द झाली', pa: 'ਰਾਈਡ ਕੈਂਸਲ ਹੋ ਗਈ', bn: 'রাইড বাতিল হয়েছে', raj: 'राइड कैंसल हुयगी' },
  'cancel.byRiderReason': { en: 'Rider cancelled: {reason}', hi: 'राइडर ने कैंसिल की: {reason}', gu: 'રાઇડરે કેન્સલ કરી: {reason}', mr: 'रायडरने रद्द केली: {reason}', pa: 'ਰਾਈਡਰ ਨੇ ਕੈਂਸਲ ਕੀਤੀ: {reason}', bn: 'রাইডার বাতিল করেছেন: {reason}', raj: 'राइडर कैंसल करी: {reason}' },
  'cancel.byRider': { en: 'The rider cancelled this ride', hi: 'राइडर ने यह राइड कैंसिल कर दी', gu: 'રાઇડરે આ રાઇડ કેન્સલ કરી', mr: 'रायडरने ही राइड रद्द केली', pa: 'ਰਾਈਡਰ ਨੇ ਇਹ ਰਾਈਡ ਕੈਂਸਲ ਕਰ ਦਿੱਤੀ', bn: 'রাইডার এই রাইড বাতিল করেছেন', raj: 'राइडर आ राइड कैंसल कर दी' },
  'cancel.byAdmin': { en: 'This ride was cancelled by Gora support: {reason}', hi: 'Gora सपोर्ट ने यह राइड कैंसिल की: {reason}', gu: 'Gora સપોર્ટે આ રાઇડ કેન્સલ કરી: {reason}', mr: 'Gora सपोर्टने ही राइड रद्द केली: {reason}', pa: 'Gora ਸਪੋਰਟ ਨੇ ਇਹ ਰਾਈਡ ਕੈਂਸਲ ਕੀਤੀ: {reason}', bn: 'Gora সাপোর্ট এই রাইড বাতিল করেছে: {reason}', raj: 'Gora सपोर्ट आ राइड कैंसल करी: {reason}' },
  'cancel.unreachable': { en: 'The rider could not reach you, so this ride was cancelled.', hi: 'राइडर आपसे संपर्क नहीं कर पाए, इसलिए यह राइड कैंसिल कर दी गई।', gu: 'રાઇડર તમારો સંપર્ક કરી શક્યા નહીં, તેથી આ રાઇડ કેન્સલ કરવામાં આવી.', mr: 'रायडर तुमच्याशी संपर्क करू शकले नाहीत, म्हणून ही राइड रद्द केली.', pa: 'ਰਾਈਡਰ ਤੁਹਾਡੇ ਨਾਲ ਸੰਪਰਕ ਨਹੀਂ ਕਰ ਸਕੇ, ਇਸ ਲਈ ਇਹ ਰਾਈਡ ਕੈਂਸਲ ਕਰ ਦਿੱਤੀ ਗਈ।', bn: 'রাইডার আপনার সাথে যোগাযোগ করতে পারেননি, তাই এই রাইড বাতিল করা হয়েছে।', raj: 'राइडर थांसूं संपर्क कोनी कर सक्या, इण सारू आ राइड कैंसल कर दी।' },
  'cancelLimit.title': { en: 'Daily cancel limit reached', hi: 'आज की कैंसिल सीमा पूरी हो गई', gu: 'આજની કેન્સલ મર્યાદા પૂરી થઈ', mr: 'आजची रद्द करण्याची मर्यादा पूर्ण झाली', pa: 'ਅੱਜ ਦੀ ਕੈਂਸਲ ਸੀਮਾ ਪੂਰੀ ਹੋ ਗਈ', bn: 'আজকের বাতিলের সীমা পূর্ণ হয়েছে', raj: 'आज री कैंसल सीमा पूरी हुयगी' },
  'cancelLimit.body': { en: 'You cancelled {count} rides today. The daily limit is {limit}. You can go online again tomorrow.', hi: 'आज आपने {count} राइड कैंसिल कीं। रोज़ की सीमा {limit} है। आप कल फिर से ऑनलाइन जा सकते हैं।', gu: 'આજે તમે {count} રાઇડ કેન્સલ કરી. રોજની મર્યાદા {limit} છે. તમે કાલે ફરી ઑનલાઇન જઈ શકશો.', mr: 'आज तुम्ही {count} राइड रद्द केल्या. दररोजची मर्यादा {limit} आहे. तुम्ही उद्या पुन्हा ऑनलाइन जाऊ शकता.', pa: 'ਅੱਜ ਤੁਸੀਂ {count} ਰਾਈਡਾਂ ਕੈਂਸਲ ਕੀਤੀਆਂ। ਰੋਜ਼ਾਨਾ ਸੀਮਾ {limit} ਹੈ। ਤੁਸੀਂ ਕੱਲ੍ਹ ਦੁਬਾਰਾ ਆਨਲਾਈਨ ਜਾ ਸਕਦੇ ਹੋ।', bn: 'আজ আপনি {count}টি রাইড বাতিল করেছেন। দৈনিক সীমা {limit}। আপনি আগামীকাল আবার অনলাইনে যেতে পারবেন।', raj: 'आज थे {count} राइड कैंसल करी। रोज री सीमा {limit} है। थे काल फेरूं ऑनलाइन जा सको।' },
  'cancelLimit.bodyOne': { en: 'You cancelled 1 ride today. The daily limit is {limit}. You can go online again tomorrow.', hi: 'आज आपने 1 राइड कैंसिल की। रोज़ की सीमा {limit} है। आप कल फिर से ऑनलाइन जा सकते हैं।', gu: 'આજે તમે 1 રાઇડ કેન્સલ કરી. રોજની મર્યાદા {limit} છે. તમે કાલે ફરી ઑનલાઇન જઈ શકશો.', mr: 'आज तुम्ही 1 राइड रद्द केली. दररोजची मर्यादा {limit} आहे. तुम्ही उद्या पुन्हा ऑनलाइन जाऊ शकता.', pa: 'ਅੱਜ ਤੁਸੀਂ 1 ਰਾਈਡ ਕੈਂਸਲ ਕੀਤੀ। ਰੋਜ਼ਾਨਾ ਸੀਮਾ {limit} ਹੈ। ਤੁਸੀਂ ਕੱਲ੍ਹ ਦੁਬਾਰਾ ਆਨਲਾਈਨ ਜਾ ਸਕਦੇ ਹੋ।', bn: 'আজ আপনি 1টি রাইড বাতিল করেছেন। দৈনিক সীমা {limit}। আপনি আগামীকাল আবার অনলাইনে যেতে পারবেন।', raj: 'आज थे 1 राइड कैंसल करी। रोज री सीमा {limit} है। थे काल फेरूं ऑनलाइन जा सको।' },
  // Payment method
  'payMode.title': { en: 'Payment method changed', hi: 'पेमेंट का तरीका बदला', gu: 'પેમેન્ટની રીત બદલાઈ', mr: 'पेमेंटची पद्धत बदलली', pa: 'ਪੇਮੈਂਟ ਦਾ ਤਰੀਕਾ ਬਦਲਿਆ', bn: 'পেমেন্টের পদ্ধতি বদলেছে', raj: 'पेमेंट रो तरीको बदळग्यो' },
  'payMode.body': { en: 'The rider will now pay by {mode}.', hi: 'राइडर अब {mode} से पेमेंट करेंगे।', gu: 'રાઇડર હવે {mode} થી પેમેન્ટ કરશે.', mr: 'रायडर आता {mode} ने पेमेंट करतील.', pa: 'ਰਾਈਡਰ ਹੁਣ {mode} ਨਾਲ ਪੇਮੈਂਟ ਕਰਨਗੇ।', bn: 'রাইডার এখন {mode} দিয়ে পেমেন্ট করবেন।', raj: 'राइडर अबै {mode} सूं पेमेंट करसी।' },
  'payMode.cash': { en: 'Cash', hi: 'कैश', gu: 'રોકડ', mr: 'कॅश', pa: 'ਨਕਦ', bn: 'ক্যাশ', raj: 'कैश' },
  'payMode.wallet': { en: 'Gora wallet', hi: 'Gora वॉलेट', gu: 'Gora વૉલેટ', mr: 'Gora वॉलेट', pa: 'Gora ਵਾਲੇਟ', bn: 'Gora ওয়ালেট', raj: 'Gora वॉलेट' },
  'payMode.online': { en: 'Online (UPI / card)', hi: 'ऑनलाइन (UPI / कार्ड)', gu: 'ઑનલાઇન (UPI / કાર્ડ)', mr: 'ऑनलाइन (UPI / कार्ड)', pa: 'ਆਨਲਾਈਨ (UPI / ਕਾਰਡ)', bn: 'অনলাইন (UPI / কার্ড)', raj: 'ऑनलाइन (UPI / कार्ड)' },
  // Captain help (lib/driver-help)
  'help.near.title': { en: 'A captain near you needs help', hi: 'आपके पास एक कैप्टन को मदद चाहिए', gu: 'તમારી નજીક એક કૅપ્ટનને મદદ જોઈએ છે', mr: 'तुमच्या जवळच्या एका कॅप्टनला मदत हवी आहे', pa: 'ਤੁਹਾਡੇ ਨੇੜੇ ਇੱਕ ਕੈਪਟਨ ਨੂੰ ਮਦਦ ਚਾਹੀਦੀ ਹੈ', bn: 'আপনার কাছের একজন ক্যাপ্টেনের সাহায্য দরকার', raj: 'थारै नैड़ै एक कैप्टन नै मदद चाइजै' },
  'help.near.body': { en: '{type} · {km} km away', hi: '{type} · {km} किमी दूर', gu: '{type} · {km} કિમી દૂર', mr: '{type} · {km} किमी दूर', pa: '{type} · {km} ਕਿਮੀ ਦੂਰ', bn: '{type} · {km} কিমি দূরে', raj: '{type} · {km} किमी दूर' },
  'help.near.bodyFee': { en: '{type} · {km} km away · earn ₹{fee}', hi: '{type} · {km} किमी दूर · ₹{fee} कमाएं', gu: '{type} · {km} કિમી દૂર · ₹{fee} કમાઓ', mr: '{type} · {km} किमी दूर · ₹{fee} कमवा', pa: '{type} · {km} ਕਿਮੀ ਦੂਰ · ₹{fee} ਕਮਾਓ', bn: '{type} · {km} কিমি দূরে · ₹{fee} আয় করুন', raj: '{type} · {km} किमी दूर · ₹{fee} कमावो' },
  'help.accepted.title': { en: 'Help is on the way', hi: 'मदद आ रही है', gu: 'મદદ આવી રહી છે', mr: 'मदत येत आहे', pa: 'ਮਦਦ ਆ ਰਹੀ ਹੈ', bn: 'সাহায্য আসছে', raj: 'मदद आय री है' },
  'help.accepted.body': { en: 'Captain {name} is coming to help ({type}).', hi: 'कैप्टन {name} मदद के लिए आ रहे हैं ({type})।', gu: 'કૅપ્ટન {name} મદદ માટે આવી રહ્યા છે ({type}).', mr: 'कॅप्टन {name} मदतीसाठी येत आहेत ({type}).', pa: 'ਕੈਪਟਨ {name} ਮਦਦ ਲਈ ਆ ਰਹੇ ਹਨ ({type})।', bn: 'ক্যাপ্টেন {name} সাহায্য করতে আসছেন ({type})।', raj: 'कैप्टन {name} मदद सारू आय रिया है ({type})।' },
  'help.accepted.bodyNoName': { en: 'Captain is coming to help ({type}).', hi: 'एक कैप्टन मदद के लिए आ रहे हैं ({type})।', gu: 'એક કૅપ્ટન મદદ માટે આવી રહ્યા છે ({type}).', mr: 'एक कॅप्टन मदतीसाठी येत आहेत ({type}).', pa: 'ਇੱਕ ਕੈਪਟਨ ਮਦਦ ਲਈ ਆ ਰਹੇ ਹਨ ({type})।', bn: 'একজন ক্যাপ্টেন সাহায্য করতে আসছেন ({type})।', raj: 'एक कैप्टन मदद सारू आय रिया है ({type})।' },
  'help.withdrawn.title': { en: 'Your helper could not come', hi: 'आपके मददगार नहीं आ पाएंगे', gu: 'તમારા મદદગાર આવી શકશે નહીં', mr: 'तुमचे मदतनीस येऊ शकणार नाहीत', pa: 'ਤੁਹਾਡੇ ਮਦਦਗਾਰ ਨਹੀਂ ਆ ਸਕਣਗੇ', bn: 'আপনার সাহায্যকারী আসতে পারবেন না', raj: 'थारा मददगार कोनी आ सकैला' },
  'help.withdrawn.body': { en: 'We are asking other captains near you.', hi: 'हम आपके पास के दूसरे कैप्टन से पूछ रहे हैं।', gu: 'અમે તમારી નજીકના બીજા કૅપ્ટનને પૂછી રહ્યા છીએ.', mr: 'आम्ही तुमच्या जवळच्या इतर कॅप्टनना विचारत आहोत.', pa: 'ਅਸੀਂ ਤੁਹਾਡੇ ਨੇੜੇ ਦੇ ਹੋਰ ਕੈਪਟਨਾਂ ਨੂੰ ਪੁੱਛ ਰਹੇ ਹਾਂ।', bn: 'আমরা আপনার কাছের অন্য ক্যাপ্টেনদের জিজ্ঞেস করছি।', raj: 'म्हे थारै नैड़ै रा दूजा कैप्टनां नै पूछ रिया हां।' },
  'help.cancelled.title': { en: 'Help request cancelled', hi: 'मदद रिक्वेस्ट कैंसिल हो गई', gu: 'મદદ રિક્વેસ્ટ કેન્સલ થઈ', mr: 'मदत विनंती रद्द झाली', pa: 'ਮਦਦ ਬੇਨਤੀ ਕੈਂਸਲ ਹੋ ਗਈ', bn: 'সাহায্যের অনুরোধ বাতিল হয়েছে', raj: 'मदद रिक्वेस्ट कैंसल हुयगी' },
  'help.cancelled.body': { en: '{name} does not need help any more.', hi: '{name} को अब मदद की ज़रूरत नहीं है।', gu: '{name} ને હવે મદદની જરૂર નથી.', mr: '{name} यांना आता मदतीची गरज नाही.', pa: '{name} ਨੂੰ ਹੁਣ ਮਦਦ ਦੀ ਲੋੜ ਨਹੀਂ ਹੈ।', bn: '{name}-এর আর সাহায্যের দরকার নেই।', raj: '{name} नै अबै मदद री जरूरत कोनी।' },
  'help.theCaptain': { en: 'The captain', hi: 'कैप्टन', gu: 'કૅપ્ટન', mr: 'कॅप्टन', pa: 'ਕੈਪਟਨ', bn: 'ক্যাপ্টেন', raj: 'कैप्टन' },
  'help.closed.title': { en: 'Help request closed', hi: 'मदद रिक्वेस्ट बंद हो गई', gu: 'મદદ રિક્વેસ્ટ બંધ થઈ', mr: 'मदत विनंती बंद झाली', pa: 'ਮਦਦ ਬੇਨਤੀ ਬੰਦ ਹੋ ਗਈ', bn: 'সাহায্যের অনুরোধ বন্ধ হয়েছে', raj: 'मदद रिक्वेस्ट बंद हुयगी' },
  'help.closed.body': { en: 'Support closed the "{type}" help request.', hi: 'सपोर्ट ने "{type}" मदद रिक्वेस्ट बंद कर दी।', gu: 'સપોર્ટે "{type}" મદદ રિક્વેસ્ટ બંધ કરી.', mr: 'सपोर्टने "{type}" मदत विनंती बंद केली.', pa: 'ਸਪੋਰਟ ਨੇ "{type}" ਮਦਦ ਬੇਨਤੀ ਬੰਦ ਕਰ ਦਿੱਤੀ।', bn: 'সাপোর্ট "{type}" সাহায্যের অনুরোধ বন্ধ করেছে।', raj: 'सपोर्ट "{type}" मदद रिक्वेस्ट बंद कर दी।' },
  'help.done.title': { en: 'Thanks for helping!', hi: 'मदद करने के लिए धन्यवाद!', gu: 'મદદ કરવા બદલ આભાર!', mr: 'मदत केल्याबद्दल धन्यवाद!', pa: 'ਮਦਦ ਕਰਨ ਲਈ ਧੰਨਵਾਦ!', bn: 'সাহায্য করার জন্য ধন্যবাদ!', raj: 'मदद करण सारू धन्यवाद!' },
  'help.done.paid': { en: '₹{fee} was added to your wallet.', hi: '₹{fee} आपके वॉलेट में जोड़ दिए गए।', gu: '₹{fee} તમારા વૉલેટમાં ઉમેરાયા.', mr: '₹{fee} तुमच्या वॉलेटमध्ये जमा झाले.', pa: '₹{fee} ਤੁਹਾਡੇ ਵਾਲੇਟ ਵਿੱਚ ਜੋੜ ਦਿੱਤੇ ਗਏ।', bn: '₹{fee} আপনার ওয়ালেটে যোগ হয়েছে।', raj: '₹{fee} थारै वॉलेट में जुड़ग्या।' },
  'help.done.confirmed': { en: '{name} confirmed your help.', hi: '{name} ने आपकी मदद की पुष्टि की।', gu: '{name} એ તમારી મદદની પુષ્ટિ કરી.', mr: '{name} यांनी तुमच्या मदतीची पुष्टी केली.', pa: '{name} ਨੇ ਤੁਹਾਡੀ ਮਦਦ ਦੀ ਪੁਸ਼ਟੀ ਕੀਤੀ।', bn: '{name} আপনার সাহায্য নিশ্চিত করেছেন।', raj: '{name} थारी मदद री पुष्टि करी।' },
  'help.type.puncture': { en: 'Flat tyre / puncture', hi: 'टायर पंक्चर', gu: 'ટાયર પંક્ચર', mr: 'टायर पंक्चर', pa: 'ਟਾਇਰ ਪੰਕਚਰ', bn: 'টায়ার পাংচার', raj: 'टायर पंक्चर' },
  'help.type.battery': { en: 'Battery down (jump start)', hi: 'बैटरी डाउन (जंप स्टार्ट)', gu: 'બેટરી ડાઉન (જમ્પ સ્ટાર્ટ)', mr: 'बॅटरी डाउन (जंप स्टार्ट)', pa: 'ਬੈਟਰੀ ਡਾਊਨ (ਜੰਪ ਸਟਾਰਟ)', bn: 'ব্যাটারি ডাউন (জাম্প স্টার্ট)', raj: 'बैटरी डाउन (जंप स्टार्ट)' },
  'help.type.fuel': { en: 'Out of fuel / CNG', hi: 'पेट्रोल / CNG खत्म', gu: 'પેટ્રોલ / CNG ખતમ', mr: 'पेट्रोल / CNG संपले', pa: 'ਪੈਟਰੋਲ / CNG ਖ਼ਤਮ', bn: 'পেট্রোল / CNG শেষ', raj: 'पेट्रोल / CNG खतम' },
  'help.type.breakdown': { en: 'Vehicle breakdown', hi: 'गाड़ी खराब', gu: 'ગાડી ખરાબ', mr: 'गाडी बंद पडली', pa: 'ਗੱਡੀ ਖ਼ਰਾਬ', bn: 'গাড়ি খারাপ', raj: 'गाडी खराब' },
  'help.type.accident': { en: 'Minor accident', hi: 'छोटा एक्सीडेंट', gu: 'નાનો અકસ્માત', mr: 'छोटा अपघात', pa: 'ਛੋਟਾ ਹਾਦਸਾ', bn: 'ছোট দুর্ঘটনা', raj: 'छोटो एक्सीडेंट' },
  'help.type.other': { en: 'Something else', hi: 'कुछ और', gu: 'બીજું કંઈક', mr: 'दुसरे काहीतरी', pa: 'ਕੁਝ ਹੋਰ', bn: 'অন্য কিছু', raj: 'कीं और' },
  'help.type.help': { en: 'Help', hi: 'मदद', gu: 'મદદ', mr: 'मदत', pa: 'ਮਦਦ', bn: 'সাহায্য', raj: 'मदद' },
  // Document expiry / renewal (lib/doc-expiry, lib/doc-renewal)
  'doc.expiresToday': { en: '{name} expires today', hi: '{name} आज खत्म हो रहा है', gu: '{name} આજે એક્સપાયર થાય છે', mr: '{name} ची मुदत आज संपते', pa: '{name} ਦੀ ਮਿਆਦ ਅੱਜ ਖ਼ਤਮ ਹੋ ਰਹੀ ਹੈ', bn: '{name}-এর মেয়াদ আজ শেষ হচ্ছে', raj: '{name} आज एक्सपायर हुय रियो है' },
  'doc.expiresTomorrow': { en: '{name} expires tomorrow', hi: '{name} कल खत्म हो रहा है', gu: '{name} કાલે એક્સપાયર થાય છે', mr: '{name} ची मुदत उद्या संपते', pa: '{name} ਦੀ ਮਿਆਦ ਕੱਲ੍ਹ ਖ਼ਤਮ ਹੋ ਰਹੀ ਹੈ', bn: '{name}-এর মেয়াদ আগামীকাল শেষ হচ্ছে', raj: '{name} काल एक्सपायर हुय रियो है' },
  'doc.expiresInDays': { en: '{name} expires in {days} days', hi: '{name} {days} दिन में खत्म हो रहा है', gu: '{name} {days} દિવસમાં એક્સપાયર થાય છે', mr: '{name} ची मुदत {days} दिवसांत संपते', pa: '{name} ਦੀ ਮਿਆਦ {days} ਦਿਨਾਂ ਵਿੱਚ ਖ਼ਤਮ ਹੋ ਰਹੀ ਹੈ', bn: '{name}-এর মেয়াদ {days} দিনে শেষ হচ্ছে', raj: '{name} {days} दिनां में एक्सपायर हुय रियो है' },
  'doc.expiresBody': { en: 'Your {name} expires on {date}. Upload the renewed document so you can keep taking rides.', hi: 'आपका {name} {date} को खत्म हो रहा है। राइड लेते रहने के लिए नया डॉक्यूमेंट अपलोड करें।', gu: 'તમારું {name} {date} એ એક્સપાયર થાય છે. રાઇડ લેતા રહેવા માટે રિન્યૂ થયેલો દસ્તાવેજ અપલોડ કરો.', mr: 'तुमच्या {name} ची मुदत {date} रोजी संपते. राइड घेत राहण्यासाठी नूतनीकरण केलेले कागदपत्र अपलोड करा.', pa: 'ਤੁਹਾਡੇ {name} ਦੀ ਮਿਆਦ {date} ਨੂੰ ਖ਼ਤਮ ਹੋ ਰਹੀ ਹੈ। ਰਾਈਡਾਂ ਲੈਂਦੇ ਰਹਿਣ ਲਈ ਰੀਨਿਊ ਹੋਇਆ ਦਸਤਾਵੇਜ਼ ਅੱਪਲੋਡ ਕਰੋ।', bn: 'আপনার {name}-এর মেয়াদ {date} তারিখে শেষ হচ্ছে। রাইড নিতে থাকতে রিনিউ করা ডকুমেন্ট আপলোড করুন।', raj: 'थारो {name} {date} नै एक्सपायर हुय रियो है। राइड लेता रैवण सारू रिन्यू हुयोड़ो कागजात अपलोड करो।' },
  'renewal.approved.title': { en: '{name} renewal approved', hi: '{name} रिन्यूअल मंज़ूर हो गया', gu: '{name} રિન્યૂઅલ મંજૂર થયું', mr: '{name} नूतनीकरण मंजूर झाले', pa: '{name} ਰੀਨਿਊਅਲ ਮਨਜ਼ੂਰ ਹੋ ਗਿਆ', bn: '{name} রিনিউয়াল অনুমোদিত হয়েছে', raj: '{name} रिन्यूअल मंजूर हुयग्यो' },
  'renewal.approved.body': { en: 'Your {name} renewal is approved. You can go online.', hi: 'आपका {name} रिन्यूअल मंज़ूर हो गया। आप ऑनलाइन जा सकते हैं।', gu: 'તમારું {name} રિન્યૂઅલ મંજૂર થયું. તમે ઑનલાઇન જઈ શકો છો.', mr: 'तुमचे {name} नूतनीकरण मंजूर झाले. तुम्ही ऑनलाइन जाऊ शकता.', pa: 'ਤੁਹਾਡਾ {name} ਰੀਨਿਊਅਲ ਮਨਜ਼ੂਰ ਹੋ ਗਿਆ। ਤੁਸੀਂ ਆਨਲਾਈਨ ਜਾ ਸਕਦੇ ਹੋ।', bn: 'আপনার {name} রিনিউয়াল অনুমোদিত হয়েছে। আপনি অনলাইনে যেতে পারেন।', raj: 'थारो {name} रिन्यूअल मंजूर हुयग्यो। थे ऑनलाइन जा सको।' },
  'renewal.approved.bodyStillOne': { en: 'Your {name} renewal is approved. {others} still needs renewing before you can go online.', hi: 'आपका {name} रिन्यूअल मंज़ूर हो गया। ऑनलाइन जाने से पहले {others} का रिन्यूअल अभी बाकी है।', gu: 'તમારું {name} રિન્યૂઅલ મંજૂર થયું. ઑનલાઇન જતા પહેલાં {others} નું રિન્યૂઅલ હજી બાકી છે.', mr: 'तुमचे {name} नूतनीकरण मंजूर झाले. ऑनलाइन जाण्यापूर्वी {others} चे नूतनीकरण अजून बाकी आहे.', pa: 'ਤੁਹਾਡਾ {name} ਰੀਨਿਊਅਲ ਮਨਜ਼ੂਰ ਹੋ ਗਿਆ। ਆਨਲਾਈਨ ਜਾਣ ਤੋਂ ਪਹਿਲਾਂ {others} ਦਾ ਰੀਨਿਊਅਲ ਅਜੇ ਬਾਕੀ ਹੈ।', bn: 'আপনার {name} রিনিউয়াল অনুমোদিত হয়েছে। অনলাইনে যাওয়ার আগে {others} রিনিউ করা এখনও বাকি।', raj: 'थारो {name} रिन्यूअल मंजूर हुयग्यो। ऑनलाइन जावण सूं पैलां {others} रो रिन्यूअल हाल बाकी है।' },
  'renewal.approved.bodyStillMany': { en: 'Your {name} renewal is approved. {others} still need renewing before you can go online.', hi: 'आपका {name} रिन्यूअल मंज़ूर हो गया। ऑनलाइन जाने से पहले {others} का रिन्यूअल अभी बाकी है।', gu: 'તમારું {name} રિન્યૂઅલ મંજૂર થયું. ઑનલાઇન જતા પહેલાં {others} નું રિન્યૂઅલ હજી બાકી છે.', mr: 'तुमचे {name} नूतनीकरण मंजूर झाले. ऑनलाइन जाण्यापूर्वी {others} यांचे नूतनीकरण अजून बाकी आहे.', pa: 'ਤੁਹਾਡਾ {name} ਰੀਨਿਊਅਲ ਮਨਜ਼ੂਰ ਹੋ ਗਿਆ। ਆਨਲਾਈਨ ਜਾਣ ਤੋਂ ਪਹਿਲਾਂ {others} ਦਾ ਰੀਨਿਊਅਲ ਅਜੇ ਬਾਕੀ ਹੈ।', bn: 'আপনার {name} রিনিউয়াল অনুমোদিত হয়েছে। অনলাইনে যাওয়ার আগে {others} রিনিউ করা এখনও বাকি।', raj: 'थारो {name} रिन्यूअल मंजूर हुयग्यो। ऑनलाइन जावण सूं पैलां {others} रो रिन्यूअल हाल बाकी है।' },
  'renewal.rejected.title': { en: '{name} renewal not accepted', hi: '{name} रिन्यूअल स्वीकार नहीं हुआ', gu: '{name} રિન્યૂઅલ સ્વીકારાયું નહીં', mr: '{name} नूतनीकरण स्वीकारले नाही', pa: '{name} ਰੀਨਿਊਅਲ ਸਵੀਕਾਰ ਨਹੀਂ ਹੋਇਆ', bn: '{name} রিনিউয়াল গৃহীত হয়নি', raj: '{name} रिन्यूअल मंजूर कोनी हुयो' },
  'renewal.rejected.bodyReason': { en: 'Your {name} renewal was not accepted: {reason}. Upload it again.', hi: 'आपका {name} रिन्यूअल स्वीकार नहीं हुआ: {reason}। कृपया फिर से अपलोड करें।', gu: 'તમારું {name} રિન્યૂઅલ સ્વીકારાયું નહીં: {reason}. કૃપા કરીને ફરી અપલોડ કરો.', mr: 'तुमचे {name} नूतनीकरण स्वीकारले नाही: {reason}. कृपया पुन्हा अपलोड करा.', pa: 'ਤੁਹਾਡਾ {name} ਰੀਨਿਊਅਲ ਸਵੀਕਾਰ ਨਹੀਂ ਹੋਇਆ: {reason}। ਕਿਰਪਾ ਕਰਕੇ ਦੁਬਾਰਾ ਅੱਪਲੋਡ ਕਰੋ।', bn: 'আপনার {name} রিনিউয়াল গৃহীত হয়নি: {reason}। অনুগ্রহ করে আবার আপলোড করুন।', raj: 'थारो {name} रिन्यूअल मंजूर कोनी हुयो: {reason}। फेरूं अपलोड करो।' },
  'renewal.rejected.body': { en: 'Your {name} renewal was not accepted. Upload it again.', hi: 'आपका {name} रिन्यूअल स्वीकार नहीं हुआ। कृपया फिर से अपलोड करें।', gu: 'તમારું {name} રિન્યૂઅલ સ્વીકારાયું નહીં. કૃપા કરીને ફરી અપલોડ કરો.', mr: 'तुमचे {name} नूतनीकरण स्वीकारले नाही. कृपया पुन्हा अपलोड करा.', pa: 'ਤੁਹਾਡਾ {name} ਰੀਨਿਊਅਲ ਸਵੀਕਾਰ ਨਹੀਂ ਹੋਇਆ। ਕਿਰਪਾ ਕਰਕੇ ਦੁਬਾਰਾ ਅੱਪਲੋਡ ਕਰੋ।', bn: 'আপনার {name} রিনিউয়াল গৃহীত হয়নি। অনুগ্রহ করে আবার আপলোড করুন।', raj: 'थारो {name} रिन्यूअल मंजूर कोनी हुयो। फेरूं अपलोड करो।' },
  // Lost item (lib/lost-item)
  'lost.title': { en: 'A rider may have left something in your vehicle', hi: 'हो सकता है किसी राइडर का सामान आपकी गाड़ी में छूट गया हो', gu: 'કદાચ કોઈ રાઇડરનો સામાન તમારી ગાડીમાં રહી ગયો છે', mr: 'कदाचित एखाद्या रायडरचे सामान तुमच्या गाडीत राहिले आहे', pa: 'ਹੋ ਸਕਦਾ ਹੈ ਕਿਸੇ ਰਾਈਡਰ ਦਾ ਸਮਾਨ ਤੁਹਾਡੀ ਗੱਡੀ ਵਿੱਚ ਰਹਿ ਗਿਆ ਹੋਵੇ', bn: 'হয়তো কোনো রাইডারের জিনিস আপনার গাড়িতে রয়ে গেছে', raj: 'हो सकै किणी राइडर रो सामान थारी गाडी में रैयग्यो होवै' },
  'lost.body': { en: 'From your ride on {date}: "{item}". Please check and answer in the app.', hi: '{date} की आपकी राइड से: "{item}"। कृपया गाड़ी में देखें और ऐप में जवाब दें।', gu: '{date} ની તમારી રાઇડમાંથી: "{item}". કૃપા કરીને ગાડીમાં જુઓ અને એપમાં જવાબ આપો.', mr: '{date} रोजीच्या तुमच्या राइडमधून: "{item}". कृपया गाडीत पाहा आणि ॲपमध्ये उत्तर द्या.', pa: '{date} ਦੀ ਤੁਹਾਡੀ ਰਾਈਡ ਤੋਂ: "{item}"। ਕਿਰਪਾ ਕਰਕੇ ਗੱਡੀ ਵਿੱਚ ਵੇਖੋ ਅਤੇ ਐਪ ਵਿੱਚ ਜਵਾਬ ਦਿਓ।', bn: '{date} তারিখের আপনার রাইড থেকে: "{item}"। অনুগ্রহ করে গাড়িতে দেখুন এবং অ্যাপে উত্তর দিন।', raj: '{date} री थारी राइड सूं: "{item}"। गाडी में देखो अर ऐप में जवाब दो।' },
  // Vehicles (lib/driver-vehicles, vehicles/{id}/share)
  'vehicle.claim.title': { en: 'Vehicle alert', hi: 'गाड़ी अलर्ट', gu: 'ગાડી અલર્ટ', mr: 'गाडी अलर्ट', pa: 'ਗੱਡੀ ਅਲਰਟ', bn: 'গাড়ি অ্যালার্ট', raj: 'गाडी अलर्ट' },
  'vehicle.claim.body': { en: 'Someone tried to add your vehicle {plate} to another account. If this was not you, please contact support.', hi: 'किसी ने आपकी गाड़ी {plate} को दूसरे अकाउंट में जोड़ने की कोशिश की। अगर यह आप नहीं थे, तो कृपया सपोर्ट से संपर्क करें।', gu: 'કોઈએ તમારી ગાડી {plate} ને બીજા એકાઉન્ટમાં ઉમેરવાનો પ્રયાસ કર્યો. જો એ તમે ન હો, તો કૃપા કરીને સપોર્ટનો સંપર્ક કરો.', mr: 'कोणीतरी तुमची गाडी {plate} दुसऱ्या खात्यात जोडण्याचा प्रयत्न केला. ते तुम्ही नसाल तर कृपया सपोर्टशी संपर्क करा.', pa: 'ਕਿਸੇ ਨੇ ਤੁਹਾਡੀ ਗੱਡੀ {plate} ਨੂੰ ਦੂਜੇ ਖਾਤੇ ਵਿੱਚ ਜੋੜਨ ਦੀ ਕੋਸ਼ਿਸ਼ ਕੀਤੀ। ਜੇ ਇਹ ਤੁਸੀਂ ਨਹੀਂ ਸੀ, ਤਾਂ ਕਿਰਪਾ ਕਰਕੇ ਸਪੋਰਟ ਨਾਲ ਸੰਪਰਕ ਕਰੋ।', bn: 'কেউ আপনার গাড়ি {plate} অন্য অ্যাকাউন্টে যোগ করার চেষ্টা করেছে। এটি আপনি না হলে অনুগ্রহ করে সাপোর্টে যোগাযোগ করুন।', raj: 'किणी थारी गाडी {plate} नै दूजा अकाउंट में जोड़ण री कोसिस करी। जे ओ थे कोनी हो, तो सपोर्ट सूं संपर्क करो।' },
  'vehicle.shared.title': { en: 'Vehicle shared with you', hi: 'आपके साथ गाड़ी शेयर की गई', gu: 'તમારી સાથે ગાડી શેર કરવામાં આવી', mr: 'तुमच्यासोबत गाडी शेअर केली', pa: 'ਤੁਹਾਡੇ ਨਾਲ ਗੱਡੀ ਸ਼ੇਅਰ ਕੀਤੀ ਗਈ', bn: 'আপনার সাথে গাড়ি শেয়ার করা হয়েছে', raj: 'थारै साथै गाडी शेयर करी' },
  'vehicle.shared.body': { en: '{name} shared {plate} with you. Add it in My vehicles to drive it in your shift.', hi: '{name} ने {plate} आपके साथ शेयर की। अपनी शिफ्ट में चलाने के लिए इसे मेरी गाड़ियाँ में जोड़ें।', gu: '{name} એ {plate} તમારી સાથે શેર કરી. તમારી શિફ્ટમાં ચલાવવા માટે તેને મારા વાહનો માં ઉમેરો.', mr: '{name} यांनी {plate} तुमच्यासोबत शेअर केली. तुमच्या शिफ्टमध्ये चालवण्यासाठी ती माझ्या गाड्या मध्ये जोडा.', pa: '{name} ਨੇ {plate} ਤੁਹਾਡੇ ਨਾਲ ਸ਼ੇਅਰ ਕੀਤੀ। ਆਪਣੀ ਸ਼ਿਫਟ ਵਿੱਚ ਚਲਾਉਣ ਲਈ ਇਸਨੂੰ ਮੇਰੀਆਂ ਗੱਡੀਆਂ ਵਿੱਚ ਜੋੜੋ।', bn: '{name} {plate} আপনার সাথে শেয়ার করেছেন। আপনার শিফটে চালাতে এটি আমার গাড়ি-তে যোগ করুন।', raj: '{name} {plate} थारै साथै शेयर करी। आपरी शिफ्ट में चलावण सारू इणनै म्हारी गाड़ियां में जोड़ो।' },
  'vehicle.shared.someone': { en: 'A Gora Captain', hi: 'एक Gora कैप्टन', gu: 'એક Gora કૅપ્ટન', mr: 'एक Gora कॅप्टन', pa: 'ਇੱਕ Gora ਕੈਪਟਨ', bn: 'একজন Gora ক্যাপ্টেন', raj: 'एक Gora कैप्टन' },
  // Admin approval of a vehicle the captain added (lib/vehicle-review). {plate} as
  // stored; {reason} is the admin's words, as they are.
  'vehicle.review.approved.title': { en: 'Vehicle approved', hi: 'गाड़ी मंज़ूर हो गई', gu: 'ગાડી મંજૂર થઈ', mr: 'गाडी मंजूर झाली', pa: 'ਗੱਡੀ ਮਨਜ਼ੂਰ ਹੋ ਗਈ', bn: 'গাড়ি অনুমোদিত হয়েছে', raj: 'गाडी मंजूर हुयगी' },
  'vehicle.review.approved.body': { en: '{plate} is approved. You can use it from My vehicles.', hi: '{plate} मंज़ूर हो गई। आप इसे मेरी गाड़ियाँ से इस्तेमाल कर सकते हैं।', gu: '{plate} મંજૂર થઈ. તમે તેને મારા વાહનો માંથી વાપરી શકો છો.', mr: '{plate} मंजूर झाली. तुम्ही ती माझ्या गाड्या मधून वापरू शकता.', pa: '{plate} ਮਨਜ਼ੂਰ ਹੋ ਗਈ। ਤੁਸੀਂ ਇਸਨੂੰ ਮੇਰੀਆਂ ਗੱਡੀਆਂ ਵਿੱਚੋਂ ਵਰਤ ਸਕਦੇ ਹੋ।', bn: '{plate} অনুমোদিত হয়েছে। আপনি এটি আমার গাড়ি থেকে ব্যবহার করতে পারেন।', raj: '{plate} मंजूर हुयगी। थे इणनै म्हारी गाड़ियां सूं काम में ले सको।' },
  'vehicle.review.rejected.title': { en: 'Vehicle not approved', hi: 'गाड़ी मंज़ूर नहीं हुई', gu: 'ગાડી મંજૂર ન થઈ', mr: 'गाडी मंजूर झाली नाही', pa: 'ਗੱਡੀ ਮਨਜ਼ੂਰ ਨਹੀਂ ਹੋਈ', bn: 'গাড়ি অনুমোদিত হয়নি', raj: 'गाडी मंजूर कोनी हुई' },
  'vehicle.review.rejected.body': { en: '{plate}: {reason}. Upload its documents again.', hi: '{plate}: {reason}। कृपया इसके डॉक्यूमेंट फिर से अपलोड करें।', gu: '{plate}: {reason}. કૃપા કરીને તેના દસ્તાવેજ ફરી અપલોડ કરો.', mr: '{plate}: {reason}. कृपया तिची कागदपत्रे पुन्हा अपलोड करा.', pa: '{plate}: {reason}। ਕਿਰਪਾ ਕਰਕੇ ਇਸਦੇ ਦਸਤਾਵੇਜ਼ ਦੁਬਾਰਾ ਅਪਲੋਡ ਕਰੋ।', bn: '{plate}: {reason}। অনুগ্রহ করে এর ডকুমেন্ট আবার আপলোড করুন।', raj: '{plate}: {reason}। इणरा कागजात फेर सूं अपलोड करो।' },
  // Support
  'support.reply.title': { en: 'Support replied to your ticket', hi: 'सपोर्ट ने आपके टिकट का जवाब दिया', gu: 'સપોર્ટે તમારી ટિકિટનો જવાબ આપ્યો', mr: 'सपोर्टने तुमच्या तिकिटाला उत्तर दिले', pa: 'ਸਪੋਰਟ ਨੇ ਤੁਹਾਡੀ ਟਿਕਟ ਦਾ ਜਵਾਬ ਦਿੱਤਾ', bn: 'সাপোর্ট আপনার টিকিটের উত্তর দিয়েছে', raj: 'सपोर्ट थारी टिकट रो जवाब दियो' },
  // Booked ride reminder (lib/ride-reminders)
  'reminder.title': { en: 'Pickup at {time}', hi: 'पिकअप {time} बजे', gu: 'પિકઅપ {time} વાગ્યે', mr: 'पिकअप {time} वाजता', pa: 'ਪਿਕਅੱਪ {time} ਵਜੇ', bn: 'পিকআপ {time}-এ', raj: 'पिकअप {time} बजे' },
  'reminder.titleArea': { en: 'Pickup at {time} — {area}', hi: 'पिकअप {time} बजे — {area}', gu: 'પિકઅપ {time} વાગ્યે — {area}', mr: 'पिकअप {time} वाजता — {area}', pa: 'ਪਿਕਅੱਪ {time} ਵਜੇ — {area}', bn: 'পিকআপ {time}-এ — {area}', raj: 'पिकअप {time} बजे — {area}' },
  'reminder.bodyRide': { en: "{rider}'s booked ride starts in {min} min. Tap to open it.", hi: '{rider} की बुक की हुई राइड {min} मिनट में शुरू होगी। खोलने के लिए टैप करें।', gu: '{rider} ની બુક કરેલી રાઇડ {min} મિનિટમાં શરૂ થશે. ખોલવા માટે ટૅપ કરો.', mr: '{rider} यांची बुक केलेली राइड {min} मिनिटांत सुरू होईल. उघडण्यासाठी टॅप करा.', pa: '{rider} ਦੀ ਬੁੱਕ ਕੀਤੀ ਰਾਈਡ {min} ਮਿੰਟ ਵਿੱਚ ਸ਼ੁਰੂ ਹੋਵੇਗੀ। ਖੋਲ੍ਹਣ ਲਈ ਟੈਪ ਕਰੋ।', bn: '{rider}-এর বুক করা রাইড {min} মিনিটে শুরু হবে। খুলতে ট্যাপ করুন।', raj: '{rider} री बुक करियोड़ी राइड {min} मिनट में सरू होसी। खोलण सारू टैप करो।' },
  'reminder.bodyRideNoName': { en: 'Your booked ride starts in {min} min. Tap to open it.', hi: 'आपकी बुक की हुई राइड {min} मिनट में शुरू होगी। खोलने के लिए टैप करें।', gu: 'તમારી બુક કરેલી રાઇડ {min} મિનિટમાં શરૂ થશે. ખોલવા માટે ટૅપ કરો.', mr: 'तुमची बुक केलेली राइड {min} मिनिटांत सुरू होईल. उघडण्यासाठी टॅप करा.', pa: 'ਤੁਹਾਡੀ ਬੁੱਕ ਕੀਤੀ ਰਾਈਡ {min} ਮਿੰਟ ਵਿੱਚ ਸ਼ੁਰੂ ਹੋਵੇਗੀ। ਖੋਲ੍ਹਣ ਲਈ ਟੈਪ ਕਰੋ।', bn: 'আপনার বুক করা রাইড {min} মিনিটে শুরু হবে। খুলতে ট্যাপ করুন।', raj: 'थारी बुक करियोड़ी राइड {min} मिनट में सरू होसी। खोलण सारू टैप करो।' },
  'reminder.bodyParcel': { en: "{rider}'s booked parcel pickup starts in {min} min. Tap to open it.", hi: '{rider} का बुक किया हुआ पार्सल पिकअप {min} मिनट में शुरू होगा। खोलने के लिए टैप करें।', gu: '{rider} નું બુક કરેલું પાર્સલ પિકઅપ {min} મિનિટમાં શરૂ થશે. ખોલવા માટે ટૅપ કરો.', mr: '{rider} यांचे बुक केलेले पार्सल पिकअप {min} मिनिटांत सुरू होईल. उघडण्यासाठी टॅप करा.', pa: '{rider} ਦਾ ਬੁੱਕ ਕੀਤਾ ਪਾਰਸਲ ਪਿਕਅੱਪ {min} ਮਿੰਟ ਵਿੱਚ ਸ਼ੁਰੂ ਹੋਵੇਗਾ। ਖੋਲ੍ਹਣ ਲਈ ਟੈਪ ਕਰੋ।', bn: '{rider}-এর বুক করা পার্সেল পিকআপ {min} মিনিটে শুরু হবে। খুলতে ট্যাপ করুন।', raj: '{rider} रो बुक करियोड़ो पार्सल पिकअप {min} मिनट में सरू होसी। खोलण सारू टैप करो।' },
  'reminder.bodyParcelNoName': { en: 'Your booked parcel pickup starts in {min} min. Tap to open it.', hi: 'आपका बुक किया हुआ पार्सल पिकअप {min} मिनट में शुरू होगा। खोलने के लिए टैप करें।', gu: 'તમારું બુક કરેલું પાર્સલ પિકઅપ {min} મિનિટમાં શરૂ થશે. ખોલવા માટે ટૅપ કરો.', mr: 'तुमचे बुक केलेले पार्सल पिकअप {min} मिनिटांत सुरू होईल. उघडण्यासाठी टॅप करा.', pa: 'ਤੁਹਾਡਾ ਬੁੱਕ ਕੀਤਾ ਪਾਰਸਲ ਪਿਕਅੱਪ {min} ਮਿੰਟ ਵਿੱਚ ਸ਼ੁਰੂ ਹੋਵੇਗਾ। ਖੋਲ੍ਹਣ ਲਈ ਟੈਪ ਕਰੋ।', bn: 'আপনার বুক করা পার্সেল পিকআপ {min} মিনিটে শুরু হবে। খুলতে ট্যাপ করুন।', raj: 'थारो बुक करियोड़ो पार्सल पिकअप {min} मिनट में सरू होसी। खोलण सारू टैप करो।' },
  // Ride chat (lib/ride-chat)
  'chat.rider': { en: 'Rider', hi: 'राइडर', gu: 'રાઇડર', mr: 'रायडर', pa: 'ਰਾਈਡਰ', bn: 'রাইডার', raj: 'राइडर' },
  'chat.voice': { en: '🎤 Voice message', hi: '🎤 वॉइस मैसेज', gu: '🎤 વૉઇસ મેસેજ', mr: '🎤 व्हॉइस मेसेज', pa: '🎤 ਵੌਇਸ ਮੈਸੇਜ', bn: '🎤 ভয়েস মেসেজ', raj: '🎤 वॉइस मैसेज' },
  'chat.location': { en: '📍 Live location', hi: '📍 लाइव लोकेशन', gu: '📍 લાઇવ લોકેશન', mr: '📍 लाइव्ह लोकेशन', pa: '📍 ਲਾਈਵ ਲੋਕੇਸ਼ਨ', bn: '📍 লাইভ লোকেশন', raj: '📍 लाइव लोकेशन' },
  // Set offline for sending no location (lib/dispatch sweepStaleOnlineDrivers)
  'offline.title': { en: 'You are offline', hi: 'आप ऑफ़लाइन हैं', gu: 'તમે ઑફલાઇન છો', mr: 'तुम्ही ऑफलाइन आहात', pa: 'ਤੁਸੀਂ ਔਫਲਾਈਨ ਹੋ', bn: 'আপনি অফলাইনে আছেন', raj: 'थे ऑफलाइन हो' },
  'offline.body': { en: 'Gora Captain was closed, so you were set offline. Open the app to go online again.', hi: 'Gora Captain बंद हो गया था, इसलिए आपको ऑफ़लाइन कर दिया गया। फिर से ऑनलाइन जाने के लिए ऐप खोलें।', gu: 'Gora Captain બંધ થઈ ગયું હતું, તેથી તમને ઑફલાઇન કરી દેવામાં આવ્યા. ફરી ઑનલાઇન થવા માટે એપ ખોલો.', mr: 'Gora Captain बंद झाले होते, म्हणून तुम्हाला ऑफलाइन केले. पुन्हा ऑनलाइन होण्यासाठी ॲप उघडा.', pa: 'Gora Captain ਬੰਦ ਹੋ ਗਿਆ ਸੀ, ਇਸ ਲਈ ਤੁਹਾਨੂੰ ਔਫਲਾਈਨ ਕਰ ਦਿੱਤਾ ਗਿਆ। ਦੁਬਾਰਾ ਆਨਲਾਈਨ ਹੋਣ ਲਈ ਐਪ ਖੋਲ੍ਹੋ।', bn: 'Gora Captain বন্ধ হয়ে গিয়েছিল, তাই আপনাকে অফলাইন করা হয়েছে। আবার অনলাইনে যেতে অ্যাপ খুলুন।', raj: 'Gora Captain बंद हुयग्यो हो, इण सारू थानै ऑफलाइन कर दियो। फेरूं ऑनलाइन जावण सारू ऐप खोलो।' },
} satisfies Record<string, Entry>

export type DriverTextKey = keyof typeof DRIVER_TEXTS
export type DriverText = { key: DriverTextKey; params?: Record<string, string | number | null | undefined> }

/** The text of `key` in `lang` (English when that language has none), {placeholders} filled. */
export function dt(lang: string | null | undefined, key: DriverTextKey, params: Record<string, string | number | null | undefined> = {}): string {
  const e: Entry = (DRIVER_TEXTS as Record<string, Entry>)[key]
  if (!e) return String(key)
  const l = cleanDriverLang(lang)
  const tpl = (l && l !== 'en' && (e as any)[l]) || e.en
  return tpl.replace(/\{(\w+)\}/g, (m: string, k: string) => (params[k] != null ? String(params[k]) : m))
}

/** A help type's name in `lang` (lib/driver-help HELP_TYPES keys). */
export function helpTypeText(lang: string | null | undefined, type: any): string {
  const k = `help.type.${String(type || '')}` as DriverTextKey
  return (DRIVER_TEXTS as Record<string, Entry>)[k] ? dt(lang, k) : dt(lang, 'help.type.help')
}

/** A help type as a nested text (for params), e.g. { type: helpTypeRef(h.type) }. */
export function helpTypeRef(type: any): DriverText {
  const k = `help.type.${String(type || '')}`
  return { key: ((DRIVER_TEXTS as Record<string, Entry>)[k] ? k : 'help.type.help') as DriverTextKey }
}

/** The captain's stored app language (null = English). */
export async function driverLangOf(driverId: any): Promise<DriverLang | null> {
  if (!driverId) return null
  try {
    const { default: Driver } = await import('@/models/Driver')
    const d: any = await Driver.findById(driverId).select('appLanguage').lean()
    return cleanDriverLang(d?.appLanguage)
  } catch { return null }
}

/** A text whose params may themselves be texts (rendered in the same language). */
export type DriverTextParam = string | number | null | undefined | DriverText
export type DriverPushText = { key: DriverTextKey; params?: Record<string, DriverTextParam> }

/** Renders a DriverPushText (nested texts in params included) in `lang`. */
export function renderDriverText(lang: string | null | undefined, t: DriverPushText): string {
  const params: Record<string, string | number | null | undefined> = {}
  for (const [k, v] of Object.entries(t.params || {})) {
    params[k] = v && typeof v === 'object' && 'key' in v ? dt(lang, v.key, (v.params || {}) as any) : (v as any)
  }
  return dt(lang, t.key, params)
}

/**
 * A push message for a captain: English title / body (what a caller or test
 * sees) plus the keys pushToDriver renders in the captain's language.
 */
export function driverMsg<T extends object = {}>(title: DriverPushText, body: DriverPushText, rest?: T):
  T & { title: string; body: string; i18n: { title: DriverPushText; body: DriverPushText } } {
  return { ...(rest || ({} as T)), title: renderDriverText('en', title), body: renderDriverText('en', body), i18n: { title, body } }
}
