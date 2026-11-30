import type { Metadata } from 'next'
import { LegalDoc } from '@/components/legal-doc'

export const metadata: Metadata = { title: 'Privacy Policy — Gora Cabs', description: 'How Gora Cabs collects and uses your data.' }

export default function PrivacyPage() {
  return (
    <LegalDoc
      title="Privacy Policy"
      updated="30 November 2026"
      intro="This policy explains what Gora Cabs collects when you use the Gora Cabs rider app or the Gora Captain driver app, why, and the choices you have."
      groups={[
        {
          name: 'Riders (Gora Cabs app)',
          sections: [
            { h: 'Information we collect', p: ['Your name, phone number, email (optional), the places you book rides to and from, payments and wallet activity, and your location while you use the app.'] },
            { h: 'How we use it', p: ['To find you a driver, show the route and fare, process payments and refunds, keep rides safe and give you support.'] },
            { h: 'Location', p: ['We use your location to set the pickup and show nearby vehicles and places. During a ride your driver sees the pickup and drop you chose.'] },
            { h: 'Sharing', p: ['Your driver sees your first name, pickup and drop during an active ride. Payments go through certified payment partners. We never sell your personal data.'] },
            { h: 'Safety', p: ['If you use SOS, we share your ride and location with our safety team and the emergency contacts you choose.'] },
          ],
        },
        {
          name: 'Drivers (Gora Captain app)',
          sections: [
            { h: 'Information we collect', p: ['Your name, phone number, email, vehicle and bank details, the documents you upload, a face photo for identity checks, and your live location while you are online.'] },
            { h: 'How we use it', p: ['To match you with ride requests, process payments and payouts, verify your identity and provide support. Location is used to send you nearby requests and for navigation.'] },
            { h: 'Location', p: ['We access your location while you are ONLINE, including when the app is in the background, so we can send you nearby requests and share your position with the rider during an active ride. Go offline at any time to stop this.'] },
            { h: 'Sharing', p: ['Riders see your name, photo, vehicle and live location during an active ride. Bank details are shared only with our payment partner to process withdrawals. We never sell your personal data.'] },
          ],
        },
        {
          name: 'For everyone',
          sections: [
            { h: 'Security', p: ['Your information is stored with restricted access. Card and UPI payments are handled by certified payment gateways; we do not store card numbers.'] },
            { h: 'Your rights', p: ['You can ask to see, correct or delete your data from Help & Support in the app, or close your account from the app’s Delete Account option. Some records (for example tax invoices) are kept as the law requires.'] },
          ],
        },
      ]}
    />
  )
}
