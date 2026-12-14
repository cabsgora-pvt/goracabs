import type { Metadata } from 'next'
import { PublicShell } from '@/components/legal-doc'
import { loadPublicInfo } from '@/lib/public-info'
import { DeleteAccountForm } from './delete-account-form'

export const dynamic = 'force-dynamic'
export const metadata: Metadata = { title: 'Delete your account — Gora Cabs', description: 'Ask Gora Cabs to delete your rider or driver account and its data.' }

// Public (no login): Google Play / App Store "delete account" link. The form
// talks to /api/public/delete-account, which never issues a login token.
export default async function DeleteAccountPage() {
  const { company, links, deletionDays } = await loadPublicInfo()
  return (
    <PublicShell title="Delete your account" subtitle="Gora Cabs (riders) and Gora Captain (drivers)" company={company} links={links}>
      <div className="mt-6 space-y-2 text-gray-700">
        <p>You can also do this inside the app. We confirm your number with an OTP, then your account is deleted within <strong>{deletionDays} days</strong>; you can cancel from the app before then.</p>
        <p><strong>Deleted:</strong> your name, email, photos, identity documents, bank / UPI details, face data, saved places, emergency contacts and location. Your phone number is replaced by a code keeping only its last 4 digits.</p>
        <p><strong>Kept</strong> (for accounts, tax and disputes, with your phone number masked): rides and their chat, payments and wallet records, support tickets and SOS alerts. See the <a className="text-[#1C2656] underline" href="/privacy">Privacy Policy</a>.</p>
        <p>Any money left in your wallet is lost when the account is deleted. Accounts with an active ride, or drivers who owe Gora money, are deleted once that is settled.</p>
      </div>
      <DeleteAccountForm days={deletionDays} />
    </PublicShell>
  )
}
