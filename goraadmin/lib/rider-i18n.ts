// ─────────────────────────────────────────────────────────────────────────────
// Rider push texts in the rider's language (B25, 2026-12-23) — the rider
// counterpart of lib/driver-i18n.
//
// The rider app tells the server its language with POST
// /api/auth/user/fcm-token { token?, language } (User.appLanguage). A rider
// push built with riderMsg() carries English title / body (what callers and
// tests see, unchanged) plus the keys pushToUser (lib/push) renders in the
// rider's language when it is sent. A missing language or text falls back to
// English (same keys, same {placeholders} in every language). Values that come
// from elsewhere (a captain's name, an admin's reason, a place name, a time)
// are inserted as they are.
// ─────────────────────────────────────────────────────────────────────────────
import { DRIVER_LANGS, cleanDriverLang, type DriverLang } from './driver-i18n'

export const RIDER_LANGS = DRIVER_LANGS
export type RiderLang = DriverLang

/** A language code from the app, or null when it is not one we know. */
export function cleanRiderLang(v: any): RiderLang | null {
  return cleanDriverLang(v)
}

type Entry = { en: string } & Partial<Record<Exclude<RiderLang, 'en'>, string>>

const TOLL_TAIL = {
  en: 'You pay tolls to your driver. Tap to view or report it.',
  hi: 'टोल आप अपने ड्राइवर को देते हैं। देखने या शिकायत करने के लिए टैप करें।',
  gu: 'ટોલ તમે તમારા ડ્રાઇવરને ચૂકવો છો. જોવા કે ફરિયાદ કરવા ટૅપ કરો.',
  mr: 'टोल तुम्ही तुमच्या ड्रायव्हरला देता. पाहण्यासाठी किंवा तक्रार करण्यासाठी टॅप करा.',
  pa: 'ਟੋਲ ਤੁਸੀਂ ਆਪਣੇ ਡਰਾਈਵਰ ਨੂੰ ਦਿੰਦੇ ਹੋ। ਦੇਖਣ ਜਾਂ ਸ਼ਿਕਾਇਤ ਕਰਨ ਲਈ ਟੈਪ ਕਰੋ।',
  bn: 'টোল আপনি আপনার ড্রাইভারকে দেন। দেখতে বা অভিযোগ করতে ট্যাপ করুন।',
  raj: 'टोल थे आपरा ड्राइवर नै देवो। देखण या सिकायत करण सारू टैप करो।',
}

export const RIDER_TEXTS = {
  'raw': { en: '{text}' },
  'yourCaptain': { en: 'Your captain', hi: 'आपके कैप्टन', gu: 'તમારા કૅપ્ટન', mr: 'तुमचे कॅप्टन', pa: 'ਤੁਹਾਡੇ ਕੈਪਟਨ', bn: 'আপনার ক্যাপ্টেন', raj: 'थांरा कैप्टन' },
  // Accept
  'accept.title': { en: 'Driver on the way', hi: 'ड्राइवर रास्ते में है', gu: 'ડ્રાઇવર રસ્તામાં છે', mr: 'ड्रायव्हर येत आहे', pa: 'ਡਰਾਈਵਰ ਰਸਤੇ ਵਿੱਚ ਹੈ', bn: 'ড্রাইভার আসছেন', raj: 'ड्राइवर रस्तै में है' },
  'accept.bodyEta': { en: '{name} arrives in about {min} min', hi: '{name} लगभग {min} मिनट में पहुँचेंगे', gu: '{name} લગભગ {min} મિનિટમાં પહોંચશે', mr: '{name} सुमारे {min} मिनिटांत पोहोचतील', pa: '{name} ਲਗਭਗ {min} ਮਿੰਟ ਵਿੱਚ ਪਹੁੰਚਣਗੇ', bn: '{name} প্রায় {min} মিনিটে পৌঁছাবেন', raj: '{name} लगभग {min} मिनट में पूगसी' },
  'accept.body': { en: '{name} has accepted your ride', hi: '{name} ने आपकी राइड स्वीकार कर ली है', gu: '{name} એ તમારી રાઇડ સ્વીકારી છે', mr: '{name} यांनी तुमची राइड स्वीकारली आहे', pa: '{name} ਨੇ ਤੁਹਾਡੀ ਰਾਈਡ ਸਵੀਕਾਰ ਕਰ ਲਈ ਹੈ', bn: '{name} আপনার রাইড গ্রহণ করেছেন', raj: '{name} थांरी राइड स्वीकार कर ली है' },
  // B26: a booking accepted more than an hour ahead.
  'accept.scheduledTitle': { en: 'Ride confirmed', hi: 'राइड कन्फ़र्म हो गई', gu: 'રાઇડ કન્ફર્મ થઈ', mr: 'राइड कन्फर्म झाली', pa: 'ਰਾਈਡ ਕਨਫਰਮ ਹੋ ਗਈ', bn: 'রাইড কনফার্ম হয়েছে', raj: 'राइड कन्फर्म हुयगी' },
  'accept.scheduledBody': { en: 'Captain {name} will pick you up at {time}', hi: 'कैप्टन {name} आपको {time} पर पिकअप करेंगे', gu: 'કૅપ્ટન {name} તમને {time} એ પિકઅપ કરશે', mr: 'कॅप्टन {name} तुम्हाला {time} ला पिकअप करतील', pa: 'ਕੈਪਟਨ {name} ਤੁਹਾਨੂੰ {time} ਤੇ ਪਿਕਅੱਪ ਕਰਨਗੇ', bn: 'ক্যাপ্টেন {name} আপনাকে {time}-এ পিকআপ করবেন', raj: 'कैप्टन {name} थांनै {time} पर पिकअप करसी' },
  'accept.scheduledBodyNoName': { en: 'Your captain will pick you up at {time}', hi: 'आपके कैप्टन आपको {time} पर पिकअप करेंगे', gu: 'તમારા કૅપ્ટન તમને {time} એ પિકઅપ કરશે', mr: 'तुमचे कॅप्टन तुम्हाला {time} ला पिकअप करतील', pa: 'ਤੁਹਾਡੇ ਕੈਪਟਨ ਤੁਹਾਨੂੰ {time} ਤੇ ਪਿਕਅੱਪ ਕਰਨਗੇ', bn: 'আপনার ক্যাপ্টেন আপনাকে {time}-এ পিকআপ করবেন', raj: 'थांरा कैप्टन थांनै {time} पर पिकअप करसी' },
  // Arrived / started / completed
  'arrived.title': { en: 'Your driver has arrived', hi: 'आपके ड्राइवर पहुँच गए हैं', gu: 'તમારા ડ્રાઇવર આવી ગયા છે', mr: 'तुमचे ड्रायव्हर पोहोचले आहेत', pa: 'ਤੁਹਾਡੇ ਡਰਾਈਵਰ ਪਹੁੰਚ ਗਏ ਹਨ', bn: 'আপনার ড্রাইভার পৌঁছে গেছেন', raj: 'थांरा ड्राइवर पूगग्या है' },
  'arrived.body': { en: '{name} is waiting at your pickup point', hi: '{name} आपके पिकअप पॉइंट पर इंतज़ार कर रहे हैं', gu: '{name} તમારા પિકઅપ પૉઇન્ટ પર રાહ જોઈ રહ્યા છે', mr: '{name} तुमच्या पिकअप पॉइंटवर वाट पाहत आहेत', pa: '{name} ਤੁਹਾਡੇ ਪਿਕਅੱਪ ਪੁਆਇੰਟ ਤੇ ਉਡੀਕ ਕਰ ਰਹੇ ਹਨ', bn: '{name} আপনার পিকআপ পয়েন্টে অপেক্ষা করছেন', raj: '{name} थांरै पिकअप पॉइंट पर उडीक रह्या है' },
  'arrived.bodyNoName': { en: 'Your captain is waiting at the pickup point', hi: 'आपके कैप्टन पिकअप पॉइंट पर इंतज़ार कर रहे हैं', gu: 'તમારા કૅપ્ટન પિકઅપ પૉઇન્ટ પર રાહ જોઈ રહ્યા છે', mr: 'तुमचे कॅप्टन पिकअप पॉइंटवर वाट पाहत आहेत', pa: 'ਤੁਹਾਡੇ ਕੈਪਟਨ ਪਿਕਅੱਪ ਪੁਆਇੰਟ ਤੇ ਉਡੀਕ ਕਰ ਰਹੇ ਹਨ', bn: 'আপনার ক্যাপ্টেন পিকআপ পয়েন্টে অপেক্ষা করছেন', raj: 'थांरा कैप्टन पिकअप पॉइंट पर उडीक रह्या है' },
  'start.title': { en: 'Your trip has started', hi: 'आपकी ट्रिप शुरू हो गई है', gu: 'તમારી ટ્રિપ શરૂ થઈ ગઈ છે', mr: 'तुमची ट्रिप सुरू झाली आहे', pa: 'ਤੁਹਾਡੀ ਟ੍ਰਿਪ ਸ਼ੁਰੂ ਹੋ ਗਈ ਹੈ', bn: 'আপনার ট্রিপ শুরু হয়েছে', raj: 'थांरी ट्रिप शुरू हुयगी है' },
  'start.body': { en: 'Have a safe ride!', hi: 'आपकी यात्रा सुरक्षित हो!', gu: 'તમારી સફર સુરક્ષિત રહે!', mr: 'तुमचा प्रवास सुरक्षित होवो!', pa: 'ਤੁਹਾਡਾ ਸਫ਼ਰ ਸੁਰੱਖਿਅਤ ਰਹੇ!', bn: 'আপনার যাত্রা নিরাপদ হোক!', raj: 'थांरी जात्रा सुरक्षित रैवै!' },
  'complete.title': { en: 'Trip completed', hi: 'ट्रिप पूरी हुई', gu: 'ટ્રિપ પૂરી થઈ', mr: 'ट्रिप पूर्ण झाली', pa: 'ਟ੍ਰਿਪ ਪੂਰੀ ਹੋਈ', bn: 'ট্রিপ সম্পন্ন হয়েছে', raj: 'ट्रिप पूरी हुई' },
  'complete.body': { en: 'Thanks for riding with Gora. Tap to see your bill.', hi: 'Gora के साथ सफ़र करने के लिए धन्यवाद। अपना बिल देखने के लिए टैप करें।', gu: 'Gora સાથે સફર કરવા બદલ આભાર. તમારું બિલ જોવા ટૅપ કરો.', mr: 'Gora सोबत प्रवास केल्याबद्दल धन्यवाद. तुमचे बिल पाहण्यासाठी टॅप करा.', pa: 'Gora ਨਾਲ ਸਫ਼ਰ ਕਰਨ ਲਈ ਧੰਨਵਾਦ। ਆਪਣਾ ਬਿੱਲ ਦੇਖਣ ਲਈ ਟੈਪ ਕਰੋ।', bn: 'Gora-র সাথে যাত্রার জন্য ধন্যবাদ। আপনার বিল দেখতে ট্যাপ করুন।', raj: 'Gora रै साथै सफर करण सारू धन्यवाद। आपरो बिल देखण सारू टैप करो।' },
  // Cancels
  'cancel.title': { en: 'Ride cancelled', hi: 'राइड कैंसिल हो गई', gu: 'રાઇડ કેન્સલ થઈ', mr: 'राइड रद्द झाली', pa: 'ਰਾਈਡ ਕੈਂਸਲ ਹੋ ਗਈ', bn: 'রাইড বাতিল হয়েছে', raj: 'राइड कैंसल हुयगी' },
  'cancel.bodyReason': { en: 'Your ride was cancelled: {reason}', hi: 'आपकी राइड कैंसिल हो गई: {reason}', gu: 'તમારી રાઇડ કેન્સલ થઈ: {reason}', mr: 'तुमची राइड रद्द झाली: {reason}', pa: 'ਤੁਹਾਡੀ ਰਾਈਡ ਕੈਂਸਲ ਹੋ ਗਈ: {reason}', bn: 'আপনার রাইড বাতিল হয়েছে: {reason}', raj: 'थांरी राइड कैंसल हुयगी: {reason}' },
  'cancel.body': { en: 'Your ride was cancelled', hi: 'आपकी राइड कैंसिल हो गई', gu: 'તમારી રાઇડ કેન્સલ થઈ', mr: 'तुमची राइड रद्द झाली', pa: 'ਤੁਹਾਡੀ ਰਾਈਡ ਕੈਂਸਲ ਹੋ ਗਈ', bn: 'আপনার রাইড বাতিল হয়েছে', raj: 'थांरी राइड कैंसल हुयगी' },
  'cancel.byAdmin': { en: 'Your ride was cancelled by Gora support: {reason}', hi: 'Gora सपोर्ट ने आपकी राइड कैंसिल की: {reason}', gu: 'Gora સપોર્ટે તમારી રાઇડ કેન્સલ કરી: {reason}', mr: 'Gora सपोर्टने तुमची राइड रद्द केली: {reason}', pa: 'Gora ਸਪੋਰਟ ਨੇ ਤੁਹਾਡੀ ਰਾਈਡ ਕੈਂਸਲ ਕੀਤੀ: {reason}', bn: 'Gora সাপোর্ট আপনার রাইড বাতিল করেছে: {reason}', raj: 'Gora सपोर्ट थांरी राइड कैंसल करी: {reason}' },
  'cancel.faceCheck': { en: 'Your driver could not complete a safety check, so this ride was cancelled. Any amount paid is refunded.', hi: 'आपके ड्राइवर सुरक्षा जाँच पूरी नहीं कर पाए, इसलिए यह राइड कैंसिल कर दी गई। चुकाई गई रकम वापस कर दी गई है।', gu: 'તમારા ડ્રાઇવર સુરક્ષા તપાસ પૂરી કરી શક્યા નહીં, તેથી આ રાઇડ કેન્સલ કરવામાં આવી. ચૂકવેલી રકમ પરત કરવામાં આવી છે.', mr: 'तुमचे ड्रायव्हर सुरक्षा तपासणी पूर्ण करू शकले नाहीत, म्हणून ही राइड रद्द केली. भरलेली रक्कम परत केली आहे.', pa: 'ਤੁਹਾਡੇ ਡਰਾਈਵਰ ਸੁਰੱਖਿਆ ਜਾਂਚ ਪੂਰੀ ਨਹੀਂ ਕਰ ਸਕੇ, ਇਸ ਲਈ ਇਹ ਰਾਈਡ ਕੈਂਸਲ ਕਰ ਦਿੱਤੀ ਗਈ। ਭਰੀ ਹੋਈ ਰਕਮ ਵਾਪਸ ਕਰ ਦਿੱਤੀ ਗਈ ਹੈ।', bn: 'আপনার ড্রাইভার নিরাপত্তা যাচাই শেষ করতে পারেননি, তাই এই রাইড বাতিল করা হয়েছে। পরিশোধ করা টাকা ফেরত দেওয়া হয়েছে।', raj: 'थांरा ड्राइवर सुरक्षा जांच पूरी कोनी कर सक्या, इण सारू आ राइड कैंसल कर दी। चुकायोड़ी रकम पाछी कर दी है।' },
  'redispatch.title': { en: 'Finding you another captain', hi: 'आपके लिए दूसरा कैप्टन ढूँढ रहे हैं', gu: 'તમારા માટે બીજા કૅપ્ટન શોધી રહ્યા છીએ', mr: 'तुमच्यासाठी दुसरा कॅप्टन शोधत आहोत', pa: 'ਤੁਹਾਡੇ ਲਈ ਦੂਜਾ ਕੈਪਟਨ ਲੱਭ ਰਹੇ ਹਾਂ', bn: 'আপনার জন্য অন্য ক্যাপ্টেন খুঁজছি', raj: 'थांरै सारू दूजो कैप्टन ढूंढ रह्या हां' },
  'redispatch.body': { en: 'Your captain cancelled. Finding you another captain.', hi: 'आपके कैप्टन ने कैंसिल कर दिया। आपके लिए दूसरा कैप्टन ढूँढ रहे हैं।', gu: 'તમારા કૅપ્ટને કેન્સલ કર્યું. તમારા માટે બીજા કૅપ્ટન શોધી રહ્યા છીએ.', mr: 'तुमच्या कॅप्टनने रद्द केले. तुमच्यासाठी दुसरा कॅप्टन शोधत आहोत.', pa: 'ਤੁਹਾਡੇ ਕੈਪਟਨ ਨੇ ਕੈਂਸਲ ਕਰ ਦਿੱਤਾ। ਤੁਹਾਡੇ ਲਈ ਦੂਜਾ ਕੈਪਟਨ ਲੱਭ ਰਹੇ ਹਾਂ।', bn: 'আপনার ক্যাপ্টেন বাতিল করেছেন। আপনার জন্য অন্য ক্যাপ্টেন খুঁজছি।', raj: 'थांरा कैप्टन कैंसल कर दियो। थांरै सारू दूजो कैप्टन ढूंढ रह्या हां।' },
  // No driver
  'noDriver.title': { en: 'No driver found', hi: 'कोई ड्राइवर नहीं मिला', gu: 'કોઈ ડ્રાઇવર મળ્યો નહીં', mr: 'कोणताही ड्रायव्हर मिळाला नाही', pa: 'ਕੋਈ ਡਰਾਈਵਰ ਨਹੀਂ ਮਿਲਿਆ', bn: 'কোনো ড্রাইভার পাওয়া যায়নি', raj: 'कोई ड्राइवर कोनी मिल्यो' },
  'noDriver.body': { en: 'No drivers available right now. Please try again.', hi: 'अभी कोई ड्राइवर उपलब्ध नहीं है। कृपया फिर से कोशिश करें।', gu: 'હમણાં કોઈ ડ્રાઇવર ઉપલબ્ધ નથી. કૃપા કરીને ફરી પ્રયાસ કરો.', mr: 'सध्या कोणताही ड्रायव्हर उपलब्ध नाही. कृपया पुन्हा प्रयत्न करा.', pa: 'ਇਸ ਵੇਲੇ ਕੋਈ ਡਰਾਈਵਰ ਉਪਲਬਧ ਨਹੀਂ ਹੈ। ਕਿਰਪਾ ਕਰਕੇ ਦੁਬਾਰਾ ਕੋਸ਼ਿਸ਼ ਕਰੋ।', bn: 'এখন কোনো ড্রাইভার পাওয়া যাচ্ছে না। অনুগ্রহ করে আবার চেষ্টা করুন।', raj: 'अबार कोई ड्राइवर कोनी। मेहरबानी कर नै फेरूं कोसिस करो।' },
  'noDriver.refundSoon': { en: 'No driver was available. Our team will refund your payment shortly.', hi: 'कोई ड्राइवर उपलब्ध नहीं था। हमारी टीम जल्द ही आपका पेमेंट वापस करेगी।', gu: 'કોઈ ડ્રાઇવર ઉપલબ્ધ ન હતો. અમારી ટીમ ટૂંક સમયમાં તમારું પેમેન્ટ પરત કરશે.', mr: 'कोणताही ड्रायव्हर उपलब्ध नव्हता. आमची टीम लवकरच तुमचे पेमेंट परत करेल.', pa: 'ਕੋਈ ਡਰਾਈਵਰ ਉਪਲਬਧ ਨਹੀਂ ਸੀ। ਸਾਡੀ ਟੀਮ ਜਲਦੀ ਹੀ ਤੁਹਾਡਾ ਪੇਮੈਂਟ ਵਾਪਸ ਕਰੇਗੀ।', bn: 'কোনো ড্রাইভার পাওয়া যায়নি। আমাদের টিম শীঘ্রই আপনার পেমেন্ট ফেরত দেবে।', raj: 'कोई ड्राइवर कोनी हो। म्हांरी टीम जल्दी ई थांरो पेमेंट पाछो करसी।' },
  'review.title': { en: 'Still arranging your driver', hi: 'आपके लिए ड्राइवर की व्यवस्था जारी है', gu: 'તમારા માટે ડ્રાઇવરની વ્યવસ્થા ચાલુ છે', mr: 'तुमच्यासाठी ड्रायव्हरची व्यवस्था सुरू आहे', pa: 'ਤੁਹਾਡੇ ਲਈ ਡਰਾਈਵਰ ਦਾ ਪ੍ਰਬੰਧ ਜਾਰੀ ਹੈ', bn: 'আপনার জন্য ড্রাইভারের ব্যবস্থা চলছে', raj: 'थांरै सारू ड्राइवर री व्यवस्था चालू है' },
  'review.body': { en: 'We have not found a driver yet. Our team is on it and will contact you shortly.', hi: 'अभी तक ड्राइवर नहीं मिला है। हमारी टीम इस पर काम कर रही है और जल्द ही आपसे संपर्क करेगी।', gu: 'હજી સુધી ડ્રાઇવર મળ્યો નથી. અમારી ટીમ તેના પર કામ કરી રહી છે અને ટૂંક સમયમાં તમારો સંપર્ક કરશે.', mr: 'अजून ड्रायव्हर मिळालेला नाही. आमची टीम यावर काम करत आहे आणि लवकरच तुमच्याशी संपर्क करेल.', pa: 'ਹਾਲੇ ਤੱਕ ਡਰਾਈਵਰ ਨਹੀਂ ਮਿਲਿਆ। ਸਾਡੀ ਟੀਮ ਇਸ ਤੇ ਕੰਮ ਕਰ ਰਹੀ ਹੈ ਅਤੇ ਜਲਦੀ ਹੀ ਤੁਹਾਡੇ ਨਾਲ ਸੰਪਰਕ ਕਰੇਗੀ।', bn: 'এখনও ড্রাইভার পাওয়া যায়নি। আমাদের টিম কাজ করছে এবং শীঘ্রই আপনার সাথে যোগাযোগ করবে।', raj: 'हाल तांई ड्राइवर कोनी मिल्यो। म्हांरी टीम इण माथै काम कर री है अर जल्दी ई थांसूं संपर्क करसी।' },
  // Money
  'pay.title': { en: 'Payment requested', hi: 'पेमेंट का अनुरोध', gu: 'પેમેન્ટની વિનંતી', mr: 'पेमेंटची विनंती', pa: 'ਪੇਮੈਂਟ ਦੀ ਬੇਨਤੀ', bn: 'পেমেন্টের অনুরোধ', raj: 'पेमेंट री अरज' },
  'pay.body': { en: 'Please pay ₹{amount} for your ride', hi: 'कृपया अपनी राइड के लिए ₹{amount} का पेमेंट करें', gu: 'કૃપા કરીને તમારી રાઇડ માટે ₹{amount} ચૂકવો', mr: 'कृपया तुमच्या राइडसाठी ₹{amount} भरा', pa: 'ਕਿਰਪਾ ਕਰਕੇ ਆਪਣੀ ਰਾਈਡ ਲਈ ₹{amount} ਦਾ ਪੇਮੈਂਟ ਕਰੋ', bn: 'অনুগ্রহ করে আপনার রাইডের জন্য ₹{amount} পেমেন্ট করুন', raj: 'मेहरबानी कर नै आपरी राइड सारू ₹{amount} रो पेमेंट करो' },
  'refund.title': { en: 'Refund added to your wallet', hi: 'रिफ़ंड आपके वॉलेट में जोड़ा गया', gu: 'રિફંડ તમારા વૉલેટમાં ઉમેરાયું', mr: 'परतावा तुमच्या वॉलेटमध्ये जमा झाला', pa: 'ਰਿਫੰਡ ਤੁਹਾਡੇ ਵਾਲੇਟ ਵਿੱਚ ਜੋੜਿਆ ਗਿਆ', bn: 'রিফান্ড আপনার ওয়ালেটে যোগ হয়েছে', raj: 'रिफंड थांरै वॉलेट में जोड़्यो' },
  'refund.body': { en: '₹{amount} was refunded to your Gora wallet.', hi: '₹{amount} आपके Gora वॉलेट में वापस किए गए।', gu: '₹{amount} તમારા Gora વૉલેટમાં પરત કરવામાં આવ્યા.', mr: '₹{amount} तुमच्या Gora वॉलेटमध्ये परत केले.', pa: '₹{amount} ਤੁਹਾਡੇ Gora ਵਾਲੇਟ ਵਿੱਚ ਵਾਪਸ ਕੀਤੇ ਗਏ।', bn: '₹{amount} আপনার Gora ওয়ালেটে ফেরত দেওয়া হয়েছে।', raj: '₹{amount} थांरै Gora वॉलेट में पाछा कर दिया।' },
  'toll.title': { en: 'Toll added to your trip', hi: 'आपकी ट्रिप में टोल जोड़ा गया', gu: 'તમારી ટ્રિપમાં ટોલ ઉમેરાયો', mr: 'तुमच्या ट्रिपमध्ये टोल जोडला', pa: 'ਤੁਹਾਡੀ ਟ੍ਰਿਪ ਵਿੱਚ ਟੋਲ ਜੋੜਿਆ ਗਿਆ', bn: 'আপনার ট্রিপে টোল যোগ হয়েছে', raj: 'थांरी ट्रिप में टोल जोड़्यो' },
  'toll.body': { en: `₹{amount}. ${TOLL_TAIL.en}`, hi: `₹{amount}। ${TOLL_TAIL.hi}`, gu: `₹{amount}. ${TOLL_TAIL.gu}`, mr: `₹{amount}. ${TOLL_TAIL.mr}`, pa: `₹{amount}। ${TOLL_TAIL.pa}`, bn: `₹{amount}। ${TOLL_TAIL.bn}`, raj: `₹{amount}। ${TOLL_TAIL.raj}` },
  'toll.bodyPlace': { en: `₹{amount} at {place}. ${TOLL_TAIL.en}`, hi: `{place} पर ₹{amount}। ${TOLL_TAIL.hi}`, gu: `{place} પર ₹{amount}. ${TOLL_TAIL.gu}`, mr: `{place} येथे ₹{amount}. ${TOLL_TAIL.mr}`, pa: `{place} ਤੇ ₹{amount}। ${TOLL_TAIL.pa}`, bn: `{place}-এ ₹{amount}। ${TOLL_TAIL.bn}`, raj: `{place} पर ₹{amount}। ${TOLL_TAIL.raj}` },
  // RideCheck
  'check.title': { en: 'Is everything OK?', hi: 'क्या सब ठीक है?', gu: 'શું બધું બરાબર છે?', mr: 'सगळं ठीक आहे का?', pa: 'ਕੀ ਸਭ ਠੀਕ ਹੈ?', bn: 'সব ঠিক আছে তো?', raj: 'सगळो ठीक है के?' },
  'check.deviation': { en: 'Your ride seems to be going a different way. Tap to tell us you are OK, or get help.', hi: 'लगता है आपकी राइड किसी दूसरे रास्ते पर जा रही है। ठीक हैं तो टैप करके बताएं, या मदद लें।', gu: 'લાગે છે તમારી રાઇડ બીજા રસ્તે જઈ રહી છે. ઠીક હો તો ટૅપ કરીને જણાવો, અથવા મદદ લો.', mr: 'तुमची राइड वेगळ्या मार्गाने जात असल्याचे दिसते. ठीक असाल तर टॅप करून कळवा, किंवा मदत घ्या.', pa: 'ਲੱਗਦਾ ਹੈ ਤੁਹਾਡੀ ਰਾਈਡ ਕਿਸੇ ਹੋਰ ਰਸਤੇ ਜਾ ਰਹੀ ਹੈ। ਠੀਕ ਹੋ ਤਾਂ ਟੈਪ ਕਰਕੇ ਦੱਸੋ, ਜਾਂ ਮਦਦ ਲਓ।', bn: 'মনে হচ্ছে আপনার রাইড অন্য পথে যাচ্ছে। ঠিক থাকলে ট্যাপ করে জানান, অথবা সাহায্য নিন।', raj: 'लागै है थांरी राइड दूजै रस्तै जा री है। ठीक हो तो टैप कर नै बतावो, या मदद लेवो।' },
  'check.longStop': { en: 'Your ride has been stopped for a while. Tap to tell us you are OK, or get help.', hi: 'आपकी राइड काफ़ी देर से रुकी हुई है। ठीक हैं तो टैप करके बताएं, या मदद लें।', gu: 'તમારી રાઇડ ઘણી વારથી રોકાયેલી છે. ઠીક હો તો ટૅપ કરીને જણાવો, અથવા મદદ લો.', mr: 'तुमची राइड बराच वेळ थांबलेली आहे. ठीक असाल तर टॅप करून कळवा, किंवा मदत घ्या.', pa: 'ਤੁਹਾਡੀ ਰਾਈਡ ਕਾਫ਼ੀ ਦੇਰ ਤੋਂ ਰੁਕੀ ਹੋਈ ਹੈ। ਠੀਕ ਹੋ ਤਾਂ ਟੈਪ ਕਰਕੇ ਦੱਸੋ, ਜਾਂ ਮਦਦ ਲਓ।', bn: 'আপনার রাইড অনেকক্ষণ থেমে আছে। ঠিক থাকলে ট্যাপ করে জানান, অথবা সাহায্য নিন।', raj: 'थांरी राइड घणी देर सूं रुक्योड़ी है। ठीक हो तो टैप कर नै बतावो, या मदद लेवो।' },
  // Reminders (lib/ride-reminders)
  'reminder.titleRide': { en: 'Your ride is at {time}', hi: 'आपकी राइड {time} पर है', gu: 'તમારી રાઇડ {time} એ છે', mr: 'तुमची राइड {time} ला आहे', pa: 'ਤੁਹਾਡੀ ਰਾਈਡ {time} ਤੇ ਹੈ', bn: 'আপনার রাইড {time}-এ', raj: 'थांरी राइड {time} पर है' },
  'reminder.titleHire': { en: 'Your driver is booked for {time}', hi: 'आपका ड्राइवर {time} के लिए बुक है', gu: 'તમારો ડ્રાઇવર {time} માટે બુક છે', mr: 'तुमचा ड्रायव्हर {time} साठी बुक आहे', pa: 'ਤੁਹਾਡਾ ਡਰਾਈਵਰ {time} ਲਈ ਬੁੱਕ ਹੈ', bn: 'আপনার ড্রাইভার {time}-এর জন্য বুক করা আছে', raj: 'थांरो ड्राइवर {time} सारू बुक है' },
  'reminder.titleParcel': { en: 'Your parcel pickup is at {time}', hi: 'आपके पार्सल का पिकअप {time} पर है', gu: 'તમારા પાર્સલનું પિકઅપ {time} એ છે', mr: 'तुमच्या पार्सलचा पिकअप {time} ला आहे', pa: 'ਤੁਹਾਡੇ ਪਾਰਸਲ ਦਾ ਪਿਕਅੱਪ {time} ਤੇ ਹੈ', bn: 'আপনার পার্সেলের পিকআপ {time}-এ', raj: 'थांरै पार्सल रो पिकअप {time} पर है' },
  'reminder.bodyAssigned': { en: 'Captain {name} is assigned. Please be ready at the pickup.', hi: 'कैप्टन {name} तय हो गए हैं। कृपया पिकअप पर तैयार रहें।', gu: 'કૅપ્ટન {name} નક્કી થઈ ગયા છે. કૃપા કરીને પિકઅપ પર તૈયાર રહો.', mr: 'कॅप्टन {name} नियुक्त झाले आहेत. कृपया पिकअपला तयार रहा.', pa: 'ਕੈਪਟਨ {name} ਤੈਅ ਹੋ ਗਏ ਹਨ। ਕਿਰਪਾ ਕਰਕੇ ਪਿਕਅੱਪ ਤੇ ਤਿਆਰ ਰਹੋ।', bn: 'ক্যাপ্টেন {name} নির্ধারিত হয়েছেন। অনুগ্রহ করে পিকআপে তৈরি থাকুন।', raj: 'कैप्टन {name} तय हुयग्या है। मेहरबानी कर नै पिकअप पर त्यार रैवो।' },
  'reminder.bodyArranging': { en: "We're arranging a captain for you. You'll see their details as soon as one is assigned.", hi: 'हम आपके लिए कैप्टन की व्यवस्था कर रहे हैं। कैप्टन तय होते ही आपको उनकी जानकारी दिखेगी।', gu: 'અમે તમારા માટે કૅપ્ટનની વ્યવસ્થા કરી રહ્યા છીએ. કૅપ્ટન નક્કી થતાં જ તમને તેમની વિગતો દેખાશે.', mr: 'आम्ही तुमच्यासाठी कॅप्टनची व्यवस्था करत आहोत. कॅप्टन नियुक्त होताच तुम्हाला त्यांची माहिती दिसेल.', pa: 'ਅਸੀਂ ਤੁਹਾਡੇ ਲਈ ਕੈਪਟਨ ਦਾ ਪ੍ਰਬੰਧ ਕਰ ਰਹੇ ਹਾਂ। ਕੈਪਟਨ ਤੈਅ ਹੁੰਦੇ ਹੀ ਤੁਹਾਨੂੰ ਉਨ੍ਹਾਂ ਦੀ ਜਾਣਕਾਰੀ ਦਿਖੇਗੀ।', bn: 'আমরা আপনার জন্য ক্যাপ্টেনের ব্যবস্থা করছি। ক্যাপ্টেন নির্ধারিত হলেই আপনি তাঁর বিবরণ দেখতে পাবেন।', raj: 'म्हे थांरै सारू कैप्टन री व्यवस्था कर रह्या हां। कैप्टन तय होवतां ई थांनै वांरी जाणकारी दीखसी।' },
} satisfies Record<string, Entry>

export type RiderTextKey = keyof typeof RIDER_TEXTS
type Params = Record<string, string | number | null | undefined>
export type RiderText = { key: RiderTextKey; params?: Params }
export type RiderTextParam = string | number | null | undefined | RiderText
export type RiderPushText = { key: RiderTextKey; params?: Record<string, RiderTextParam> }

/** The text of `key` in `lang` (English when that language has none), {placeholders} filled. */
export function rt(lang: string | null | undefined, key: RiderTextKey, params: Params = {}): string {
  const e: Entry = (RIDER_TEXTS as Record<string, Entry>)[key]
  if (!e) return String(key)
  const l = cleanRiderLang(lang)
  const tpl = (l && l !== 'en' && (e as any)[l]) || e.en
  return tpl.replace(/\{(\w+)\}/g, (m: string, k: string) => (params[k] != null ? String(params[k]) : m))
}

/** Renders a RiderPushText (nested texts in params included) in `lang`. */
export function renderRiderText(lang: string | null | undefined, t: RiderPushText): string {
  const params: Params = {}
  for (const [k, v] of Object.entries(t.params || {})) {
    params[k] = v && typeof v === 'object' && 'key' in v ? rt(lang, v.key, (v.params || {}) as Params) : (v as any)
  }
  return rt(lang, t.key, params)
}

/**
 * A push message for a rider: English title / body (what a caller or test
 * sees, as before) plus the keys pushToUser renders in the rider's language.
 */
export function riderMsg<T extends object = {}>(title: RiderPushText, body: RiderPushText, rest?: T):
  T & { title: string; body: string; riderI18n: { title: RiderPushText; body: RiderPushText } } {
  return { ...(rest || ({} as T)), title: renderRiderText('en', title), body: renderRiderText('en', body), riderI18n: { title, body } }
}

/** The rider's stored app language (null = English). */
export async function riderLangOf(userId: any): Promise<RiderLang | null> {
  if (!userId) return null
  try {
    const { default: User } = await import('@/models/User')
    const u: any = await User.findById(userId).select('appLanguage').lean()
    return cleanRiderLang(u?.appLanguage)
  } catch { return null }
}
