import type { Metadata } from 'next'
import { LegalDoc } from '@/components/legal-doc'

export const metadata: Metadata = { title: 'Terms of Service — Gora Cabs', description: 'The terms for using Gora Cabs and Gora Captain.' }

export default function TermsPage() {
  return (
    <LegalDoc
      title="Terms of Service"
      updated="30 November 2026"
      intro="These terms apply when you use the Gora Cabs rider app or the Gora Captain driver app. By using either app you accept them."
      groups={[
        {
          name: 'Riders (Gora Cabs app)',
          sections: [
            { h: 'Using Gora Cabs', p: ['Gora Cabs connects you with independent drivers for rides, rentals, outstation rides, parcels and hire-a-driver. Bookings are made at the fare shown in the app.'] },
            { h: 'Fares & payment', p: ['The app shows the fare before you book. At busy times fares may be higher; the app shows this before you book. Waiting time, extra stops, extensions, tolls and tips are added as shown during the ride. Pay by cash, wallet or online.'] },
            { h: 'Cancellations', p: ['Cancelling before a driver accepts is free. After a driver has accepted, a cancellation fee may apply — the app shows the exact amount before you confirm.'] },
            { h: 'Parcels', p: ['Do not send illegal, dangerous or restricted items. You are responsible for what you send and for sharing the delivery PIN only with the receiver.'] },
            { h: 'Your conduct', p: ['Treat drivers with respect, be at the pickup on time and do not damage the vehicle. Accounts can be held or blocked for misuse.'] },
            { h: 'Refunds & rewards', p: ['Refunds for cancelled or prepaid rides go back to your Gora wallet. Referral rewards, when offered, are wallet credit for rides and are paid as described in the app.'] },
          ],
        },
        {
          name: 'Drivers (Gora Captain app)',
          sections: [
            { h: 'Eligibility', p: ['You must hold a valid driving licence and vehicle documents and be approved by Gora to accept rides.'] },
            { h: 'Your responsibilities', p: ['Drive safely and lawfully, keep your documents valid, maintain your vehicle and treat riders respectfully. You are responsible for the rides you accept.'] },
            { h: 'Earnings & commission', p: ['Fares, platform commission and any Captain Pass are shown in the app. On cash rides the commission is deducted from your wallet; on online rides your earning is credited to your wallet after commission. Tips are 100% yours. Incentives, when offered, are paid to your wallet when you reach the target shown in the app.'] },
            { h: 'Payouts', p: ['Earnings collect in your Gora wallet. Withdrawals are paid to your registered bank account after review by Gora’s team. A minimum withdrawal amount may apply.'] },
            { h: 'Cancellations & suspension', p: ['Frequent cancellations or not turning up for accepted rides may affect your rating and the requests you get. We may suspend or block accounts that break these terms, submit false documents or receive repeated complaints.'] },
          ],
        },
        {
          name: 'For everyone',
          sections: [
            { h: 'Changes', p: ['We may update these terms, fares and commission from time to time. Continuing to use the app means you accept the changes.'] },
          ],
        },
      ]}
    />
  )
}
