import type { Metadata } from 'next'
import { LegalDoc, grievanceLines } from '@/components/legal-doc'
import { loadPublicInfo, legalDate } from '@/lib/public-info'

export const dynamic = 'force-dynamic'
export const metadata: Metadata = { title: 'Terms of Service — Gora Cabs', description: 'The terms for using Gora Cabs and Gora Captain.' }

// When these terms change, raise LEGAL_TEXT_VERSIONS.terms (lib/legal.ts) so
// the apps record acceptance of the new version.
export default async function TermsPage() {
  const { company, links, versions, deletionDays } = await loadPublicInfo()
  const v = versions.termsVersion
  return (
    <LegalDoc
      title="Terms of Service"
      version={v}
      updated={legalDate(v)}
      company={company}
      links={links}
      intro={[
        `These terms are an agreement between you and ${company.name} ("Gora", "we") for the Gora Cabs rider app and the Gora Captain driver app. By signing in you accept them and our Privacy Policy (${links.privacyUrl}).`,
        'You must be 18 or older to use either app.',
      ]}
      groups={[
        {
          name: 'Riders (Gora Cabs app)',
          sections: [
            { h: 'The service', p: ['Gora connects you with drivers for rides, rentals, outstation trips, parcel delivery and hire-a-driver. The driver who accepts your booking provides the trip.'] },
            { h: 'Fares and payment', p: [
              'The app shows the fare before you book. The final amount can change for the reasons the app shows: waiting time, extra stops, extra hours or kilometres on rentals and hire-a-driver, tolls, parking charges and tips. At busy times fares may be higher; the app shows this before you book.',
              'You can pay in cash, from your Gora wallet or online through Razorpay.',
            ] },
            { h: 'Cancellations', p: ['Cancelling before a driver accepts is free. After a driver accepts, a cancellation fee may apply; the app shows the amount before you confirm. If your driver is not reachable or is clearly late, report it in the app — the ride can then be cancelled without a fee.'] },
            { h: 'Parcels', p: ['Do not send illegal, dangerous or restricted items, cash or valuables. You are responsible for what you send, for the receiver details and for sharing the delivery PIN only with the receiver.'] },
            { h: 'Your conduct', p: ['Be at the pickup on time, treat drivers with respect and do not damage the vehicle. Do not misuse the chat, SOS or reports. We can put an account on hold or block it for misuse or fraud.'] },
          ],
        },
        {
          name: 'Drivers (Gora Captain app)',
          sections: [
            { h: 'Eligibility', p: ['You must be 18 or older, hold a valid driving licence, have valid documents for your vehicle and be approved by Gora. Your documents must be genuine and kept up to date.'] },
            { h: 'Face checks', p: ['With your consent we check your face when you register and from time to time while you are online, to make sure the approved driver is the one driving. If a check fails, your account may be paused until our team reviews it.'] },
            { h: 'Your responsibilities', p: ['Drive safely and within the law, keep your vehicle roadworthy, follow the app’s pickup and trip steps (including ride PINs), and treat riders with respect. Frequent cancellations, not turning up for accepted rides or repeated complaints can lead to fewer requests, a hold or a block.'] },
            { h: 'Earnings, commission and Captain Pass', p: ['The app shows the fare, Gora’s commission and any Captain Pass price (plus GST, where shown) before you pay or accept. On cash rides the commission is taken from your Gora wallet; on online and wallet rides your earning (after commission) is added to it. Tips are yours. Incentives are paid to your wallet when you meet the target shown in the app.'] },
            { h: 'Wallet and payouts', p: ['If your wallet goes too far below zero you may not get new rides until you clear the dues. Withdrawals are paid by Gora’s team as a bank transfer to the bank account or UPI ID you registered, after review; a minimum withdrawal amount applies. Payouts are not instant.'] },
          ],
        },
        {
          name: 'For everyone',
          sections: [
            { h: 'Gora wallet', p: [{ list: [
              'The wallet holds money you add online (riders), refunds, rewards and — for drivers — earnings and dues. It is in Indian rupees and earns no interest.',
              'Rider wallet money can be used for rides and fees in the app; it cannot be withdrawn as cash or moved to another account.',
              'Referral rewards and offers, when available, are wallet credit on the terms shown in the app and can be withdrawn by Gora if they were obtained by misuse.',
              `If you delete your account, any money left in the wallet is lost. We ask you to confirm this before the request is accepted, and the account is deleted within ${deletionDays} days.`,
            ] }] },
            { h: 'Safety', p: ['In an emergency call 112 first. The SOS button also alerts Gora’s safety team. Gora cannot guarantee how quickly anyone responds.'] },
            { h: 'Accounts', p: ['Keep your phone and OTP to yourself — anything done after an OTP sign-in on your number is treated as done by you. Tell us at once if you think someone else is using your account.'] },
            { h: 'Liability', p: ['We work to keep the apps available and accurate, but maps, arrival times and availability can be wrong and the service can be interrupted. To the extent the law allows, Gora is not liable for indirect or consequential loss, and our total liability for a trip is limited to the amount you paid for that trip. Nothing in these terms limits liability that cannot be limited under Indian law, or your rights as a consumer.'] },
            { h: 'Ending use', p: [`You can stop using the apps and delete your account at any time (${links.deleteAccountUrl}). We may suspend or close an account that breaks these terms; you can ask us why through Help & Support.`] },
            { h: 'Complaints', p: [...grievanceLines(company), 'We acknowledge complaints within 24 hours and resolve them within 15 days.'] },
            { h: 'Law and changes', p: ['These terms are governed by the laws of India, and disputes are subject to the jurisdiction of the competent courts in India. We may update these terms; the version and date are at the top, and the apps ask you to accept a new version.'] },
          ],
        },
      ]}
    />
  )
}
