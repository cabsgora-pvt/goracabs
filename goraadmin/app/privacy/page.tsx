import type { Metadata } from 'next'
import { LegalDoc, grievanceLines } from '@/components/legal-doc'
import { loadPublicInfo, legalDate } from '@/lib/public-info'

export const dynamic = 'force-dynamic'
export const metadata: Metadata = { title: 'Privacy Policy — Gora Cabs', description: 'What Gora Cabs collects, why, who sees it, how long it is kept and your rights.' }

// Written from what the code actually does (2026-12-14 audit). When a data
// flow changes, change this text AND raise LEGAL_TEXT_VERSIONS.privacy
// (lib/legal.ts) so the apps record consent to the new version.
export default async function PrivacyPage() {
  const { company, links, versions, deletionDays } = await loadPublicInfo()
  const v = versions.privacyVersion
  return (
    <LegalDoc
      title="Privacy Policy"
      version={v}
      updated={legalDate(v)}
      company={company}
      links={links}
      intro={[
        `${company.name} ("Gora", "we") runs the Gora Cabs rider app and the Gora Captain driver app. This policy explains what personal data our servers collect when you use them, why, who sees it, how long we keep it and the rights you have under India's Digital Personal Data Protection Act, 2023 (DPDP Act).`,
        'We do not sell your personal data and we do not use it for advertising.',
        'The apps are for people aged 18 or over. We do not knowingly collect data from children.',
      ]}
      groups={[
        {
          name: 'Riders (Gora Cabs app)',
          sections: [
            { h: 'What we collect', p: [{ list: [
              'Account: your phone number (to sign in with an OTP), name, and — if you add them — email, profile photo and city. An administrator may record your gender for safety features. If you give an ID number or ID photo, we keep it to verify you.',
              'Rides: pickup, stops and drop (address and map position), times, vehicle type, fare and its breakdown, payment method, coupons, tips, tolls, parking, ratings and reviews, and your ride PIN.',
              'Booking for someone else, parcels and split fares: the passenger’s name and phone, the parcel sender’s and receiver’s names and phones, parcel photos, the delivery photo and signature, and the phone numbers you split a fare with.',
              'Saved places (home and work) and your referral code.',
              'Wallet and payments: top-ups, refunds, rewards and fees, and the order / payment IDs Razorpay gives us. We never see or store your card, UPI PIN or bank login.',
              'Ride chat: text and voice messages with your driver and, if you choose to share it, your live location for the pickup.',
              'Support and safety: your support tickets and chats, and the SOS alerts you raise (with your location at that moment).',
              'Location: the app uses your device location to set the pickup and show nearby vehicles. We store the positions that belong to a ride (pickup, stops, drop), not a history of where you go.',
              'Technical: a notification token for your phone, the IP address of OTP requests (kept 24 hours) and the IP address and time when you accept these terms.',
            ] }] },
            { h: 'Why we use it', p: [{ list: [
              'To sign you in, find you a driver, show routes, fares and arrival times, and complete the ride, parcel or rental you book.',
              'To take payments, give refunds and keep your wallet correct.',
              'For safety: SOS, ride PIN checks, trip sharing and reviewing complaints.',
              'For support, fraud prevention, keeping accounts and meeting legal and tax duties.',
            ] }, 'We rely on your consent (given when you sign in) and on what is needed to provide the service you asked for and to meet the law.'] },
            { h: 'What your driver sees', p: [
              'Before accepting your ride, a driver sees your name, profile photo, pickup and drop, and the passenger’s name if you booked for someone else. Once a driver accepts, they see your full name and phone number (and the passenger’s, sender’s or receiver’s number) so they can call during the trip. Afterwards their ride history shows only your name.',
            ] },
          ],
        },
        {
          name: 'Drivers (Gora Captain app)',
          sections: [
            { h: 'What we collect', p: [{ list: [
              'Account: phone number, name, email, gender (as you declare it), profile photo, city / zone.',
              'Identity and vehicle documents: Aadhaar, PAN, driving licence, RC and insurance — their numbers and the photos you upload — and your vehicles’ model, year and registration number. These files are stored privately and are visible only to Gora administrators.',
              'Face check: with your consent, a face photo and a face template (a list of numbers describing your face, made on your phone). During shifts we may ask for a new selfie to confirm the right person is driving; those photos are kept for review.',
              'Payouts: bank account details, UPI ID and UPI QR image.',
              'Location: while you are ONLINE — including when the app is in the background — your current position, so we can send you nearby requests, show you to the rider during a trip, measure trip distance and place you in the right zone. We keep your latest position (overwritten each time), not a history. Go offline to stop it.',
              'Work and money: rides, earnings, commission, wallet, Captain Pass purchases, incentives, withdrawals and ratings.',
              'Emergency contacts you add, your SOS alerts, support tickets and ride chat (text and voice).',
              'Technical: a notification token, the IP address of OTP requests (kept 24 hours) and of your acceptance of these terms.',
            ] }] },
            { h: 'Why we use it', p: [{ list: [
              'To verify you before you can drive and keep verifying that the approved driver is the one driving.',
              'To send you ride requests, run trips and navigation, and share your live position with the rider.',
              'To calculate earnings and commission, and to pay withdrawals: payouts are bank transfers made by Gora’s own team to the account you registered.',
              'For safety, support, fraud prevention, accounts and legal duties.',
            ] }] },
            { h: 'What riders see', p: [
              'During a trip the rider sees your name, photo, phone number, vehicle model and registration number, rating and live location.',
            ] },
          ],
        },
        {
          name: 'For everyone',
          sections: [
            { h: 'Who else gets your data', p: [{ list: [
              'Trip sharing: when a rider shares a trip, anyone with the link sees first names, the trip status and the live location — not phone numbers or the registration number.',
              'SOS: an alert (name, phone, ride, location) goes to Gora’s safety team by SMS / email and, for drivers, to the emergency contacts you added.',
              'Local partners: where a local partner (zone administrator) runs Gora in your city, they see that area’s rides (names, addresses, fares) and drivers (name, phone, vehicle, photo).',
              'Google: Maps Platform (place search, addresses, routes, distances and arrival times — the locations you search or book) and Firebase Cloud Messaging (app notifications, which can include the text of a chat message).',
              'Razorpay: online payments and wallet top-ups.',
              'Our SMS provider (OTP and SOS text messages: the phone number and the message) and our email provider (ride receipts when switched on, safety alerts to our team).',
              'Our server hosting provider, which stores the data for us.',
              'Government or police when the law requires it.',
            ] }, 'Service providers use the data only to provide their service to us.'] },
            { h: 'How long we keep it', p: [{ table: {
              head: ['Data', 'How long'],
              rows: [
                ['Your account profile', 'While your account is open. When it is deleted we remove your name, email, photos, documents, bank / UPI details, face data, saved places, emergency contacts and location, and replace your phone number with a code that keeps only its last 4 digits.'],
                ['Identity documents, face photos and face template, bank / UPI details', 'Until you replace them or your account is deleted; the files are then deleted from our storage.'],
                ['Rides, parcels, ratings and ride chat (last 500 messages per ride)', 'Kept after your account is deleted, for accounts, tax and disputes, with your phone number masked to its last 4 digits. We do not delete them automatically today.'],
                ['Wallet, payment, refund and withdrawal records', 'Kept, as accounting and tax law require.'],
                ['Support tickets and SOS alerts', 'Kept, with your phone number masked after your account is deleted.'],
                ['Driver location', 'Only the latest position; removed when the account is deleted.'],
                ['OTP codes', 'Deleted when used or after 5 minutes.'],
                ['OTP request log (phone number and IP address)', '24 hours.'],
                ['Consent record (version, time, IP address)', 'With your account record.'],
                ['Server backups', 'Backup copies may hold deleted data until they are replaced.'],
              ],
            } }] },
            { h: 'Deleting your account', p: [
              `In the app (the Delete account option in your profile) or on the web at ${links.deleteAccountUrl} (we confirm your number with an OTP). Your account is deleted within ${deletionDays} days, and you can cancel the request before then. It cannot be deleted during an active ride, or while a driver owes Gora money. Any money left in your wallet is lost when the account is deleted — we ask you to confirm this first. What is kept afterwards is listed in the table above.`,
            ] },
            { h: 'Your rights (DPDP Act 2023)', p: [{ list: [
              'Ask what personal data we hold about you and how we use it.',
              'Have it corrected, completed or updated.',
              'Have it erased (see “Deleting your account”).',
              'Withdraw your consent at any time — this does not affect what was done before; without it we cannot keep providing the service, so withdrawing consent means closing your account.',
              'Nominate someone to exercise these rights if you die or cannot act.',
              'Have your complaint heard by our Grievance Officer, and then by the Data Protection Board of India.',
            ] }, 'Use Help & Support in the app or write to the Grievance Officer below.'] },
            { h: 'Security', p: ['The apps talk to our servers over encrypted (HTTPS) connections. Identity documents, face photos and voice messages are stored privately and served only to the people allowed to see them; staff access is password-protected and logged. Location (GPS) details are removed from uploaded JPEG photos. No system is perfectly secure; if a breach affects you we will tell you and the authorities as the law requires.'] },
            { h: 'Grievance Officer', p: [
              ...grievanceLines(company),
              'We acknowledge complaints within 24 hours and resolve them within 15 days (Information Technology Rules, 2021).',
            ] },
            { h: 'Changes', p: [`We will update this policy when what we do with data changes; the version and date are at the top. The apps ask you to accept a new version.`] },
          ],
        },
      ]}
    />
  )
}
