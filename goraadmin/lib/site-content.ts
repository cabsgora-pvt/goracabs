// Copy for the public website's service pages. Every statement here is
// something the apps or the server actually do — sourced from the rider app's
// own screens (gora_user/lib/screens/*), the FAQs the admin published, and the
// Terms (app/(site)/terms). When a feature changes, change the line here too.
// No prices, discounts or "fastest/cheapest" claims: prices come from the
// admin's data (lib/site-data.ts) or are shown in the app before booking.

import type { VehicleKind } from './site-vehicles'

export type ServiceBadge = 'clock' | 'route' | 'package' | 'steering'

export type ServiceSlug =
  | 'bike-taxi' | 'auto-rickshaw' | 'cab' | 'rental' | 'outstation' | 'parcel-delivery' | 'hire-a-driver'

export type ServiceInfo = {
  slug: ServiceSlug
  /** Tile label, as in the rider app's Services grid. */
  label: string
  /** Page H1. */
  title: string
  /** Two-line Hinglish headline, the rider app banners' voice. */
  headline: [string, string]
  metaDescription: string
  intro: string
  /** Realistic vehicle photos (lib/site-vehicles) for this service's cards; the first leads. */
  photo: VehicleKind[]
  /** Small corner badge for services that share a vehicle photo. */
  badge?: ServiceBadge
  /** Which admin service key the vehicles must offer. */
  serviceKey: 'taxi' | 'rental' | 'outstation' | 'delivery' | 'hire_driver'
  /** For the three city-ride pages: only vehicles of these kinds. */
  kinds?: VehicleKind[]
  highlights: { title: string; text: string }[]
  steps: string[]
  notes?: string[]
}

const CITY_RIDE_HIGHLIGHTS = [
  { title: 'Fare before you book', text: 'You see the fare before you tap Book, and city rides are booked at that fare. Extra stops, tolls or airport/station parking show as separate lines when they apply.' },
  { title: 'Ride PIN', text: 'Your 4-digit PIN starts the ride. Share it only after checking the vehicle number and getting in.' },
  { title: 'Live tracking & Share', text: 'Watch your captain arrive on the map, then send a live tracking link to family or friends.' },
  { title: 'Cash or Gora wallet', text: 'Pay the captain in cash or use your Gora wallet. Online payment is shown in the app where it is available in your city.' },
]

export const CITY_RIDE_STEPS = [
  'Open the Gora Cabs app and type where you want to go.',
  'Pick your vehicle, check the fare and tap Book.',
  'See your captain, vehicle number and live location once a captain accepts.',
  'Share your ride PIN in the vehicle, ride, and pay at the end.',
]

export const SERVICES: ServiceInfo[] = [
  {
    slug: 'bike-taxi',
    label: 'Bike',
    title: 'Bike taxi',
    headline: ['Akele jaana hai?', 'Bike se pahuncho'],
    metaDescription: 'Book a Gora bike taxi: see the fare first, ride with a verified captain, track live and pay in cash or with your Gora wallet.',
    intro: 'A bike ride is made for one person on the go. Set your pickup and drop, see the fare and a verified Gora captain comes to you.',
    photo: ['bike'],
    serviceKey: 'taxi',
    kinds: ['bike'],
    highlights: CITY_RIDE_HIGHLIGHTS,
    steps: CITY_RIDE_STEPS,
  },
  {
    slug: 'auto-rickshaw',
    label: 'Auto',
    title: 'Auto rickshaw',
    headline: ['Auto chahiye?', 'App se bulao'],
    metaDescription: 'Book an auto rickshaw on Gora: fare shown before booking, verified captains, ride PIN, live tracking and cash or wallet payment.',
    intro: 'Book an auto for short city trips, with the fare shown before you book and your captain on the map.',
    photo: ['auto'],
    serviceKey: 'taxi',
    kinds: ['auto'],
    highlights: CITY_RIDE_HIGHLIGHTS,
    steps: CITY_RIDE_STEPS,
  },
  {
    slug: 'cab',
    label: 'Cab',
    title: 'Cab rides',
    headline: ['Family ke saath?', 'Cab mein aaram se'],
    metaDescription: 'Book a Gora cab in your city. Choose the car size, see the fare first, ask for a female captain, book for someone else, track live.',
    intro: 'Choose the car that fits your group. The app shows the seats, the fare and how far the nearest captain is before you book.',
    photo: ['sedan', 'cab', 'suv'],
    serviceKey: 'taxi',
    kinds: ['cab', 'sedan', 'suv'],
    highlights: [
      ...CITY_RIDE_HIGHLIGHTS.slice(0, 2),
      { title: 'Prefer a female driver', text: 'Turn it on in the cab booking screen. If a female captain is available nearby, the ride goes to her first.' },
      { title: 'Book for someone else', text: 'Choose Booking for: Someone else and add their name and phone number. The captain contacts them for the pickup.' },
    ],
    steps: CITY_RIDE_STEPS,
  },
  {
    slug: 'rental',
    label: 'Rental',
    title: 'Rentals by the hour',
    headline: ['Ghanton ke liye', 'gaadi aur captain'],
    metaDescription: 'Rent a Gora vehicle with captain by the hour. Pick an hours-and-km package, stop as often as you like, price locked when you book.',
    intro: 'One vehicle and captain for as long as you need: shopping, meetings, a day of errands. Pick a package of hours and kilometres and go.',
    photo: ['cab'],
    badge: 'clock',
    serviceKey: 'rental',
    highlights: [
      { title: 'Hours + km packages', text: 'Each package shows the hours and kilometres included. Pick the one that fits your plan.' },
      { title: 'Unlimited stops', text: 'Stop as many times as you need within the package.' },
      { title: 'Price locked at booking', text: 'The package price is fixed when you book.' },
      { title: 'Need more time?', text: 'Time or kilometres beyond the package are charged at the extra rates shown with that package.' },
    ],
    steps: [
      'Open Rental in the Gora Cabs app and set your pickup.',
      'Choose Now or Schedule a date and time.',
      'Pick a vehicle and a package, then confirm your rental.',
      'Use the vehicle for the package time; pay at the end.',
    ],
  },
  {
    slug: 'outstation',
    label: 'Outstation',
    title: 'Outstation trips',
    headline: ['Outstation', 'trip pe chalo'],
    metaDescription: 'Book a one-way or round-trip outstation cab with Gora. Schedule ahead; the km included, extra km rate, tolls and parking are shown in the app.',
    intro: 'Going to another city? Book a one-way drop or a round trip, now or for later, with a verified Gora captain.',
    photo: ['suv'],
    badge: 'route',
    serviceKey: 'outstation',
    highlights: [
      { title: 'One-way or round trip', text: 'Choose a one-way drop or a round trip that brings you back.' },
      { title: 'Clear km rules', text: 'Round trips include the kilometres per day shown on the booking screen. Kilometres above that are charged at the extra-km rate shown there.' },
      { title: 'Tolls & parking shown', text: 'Tolls and parking appear as separate lines in your fare when they apply.' },
      { title: 'Schedule ahead', text: 'Pick the date and time of your trip when you book.' },
    ],
    steps: [
      'Open Outstation in the Gora Cabs app and enter the city you are going to.',
      'Choose one-way or round trip, and the date and time.',
      'Pick your car and check the fare details.',
      'Book. Your captain’s details appear once the trip is accepted.',
    ],
  },
  {
    slug: 'parcel-delivery',
    label: 'Parcel',
    title: 'Parcel delivery',
    headline: ['Parcel bhejo,', 'tension nahi'],
    metaDescription: 'Send a parcel across your city with Gora. Live tracking from pickup to drop, a delivery PIN for the receiver and a delivery photo.',
    intro: 'Send documents, a bag or a box across town. A Gora captain picks it up and you follow it live until it is delivered.',
    photo: ['bike', 'auto'],
    badge: 'package',
    serviceKey: 'delivery',
    highlights: [
      { title: 'Live tracking', text: 'Follow your parcel on the map from pickup to drop.' },
      { title: 'Delivery PIN', text: 'Share the delivery PIN only with the receiver, so the parcel goes to the right person.' },
      { title: 'Proof of delivery', text: 'The captain records a delivery photo and the receiver’s signature at the drop.' },
      { title: 'Sender & receiver details', text: 'Add who hands over the parcel and who receives it, with their phone numbers.' },
    ],
    steps: [
      'Open Parcel in the Gora Cabs app and set pickup and drop.',
      'Add the sender and receiver details and pick the parcel size.',
      'Choose a vehicle, check the fare and book.',
      'Track it live; the receiver shares the delivery PIN at the drop.',
    ],
    notes: ['Do not send illegal, dangerous or restricted items, cash or valuables. You are responsible for what you send.'],
  },
  {
    slug: 'hire-a-driver',
    label: 'Hire driver',
    title: 'Hire a driver',
    headline: ['Apni gaadi,', 'Gora ka driver'],
    metaDescription: 'Hire a verified Gora driver for your own car, paid by the hour. Book now or schedule; any night or food charges are shown before you book.',
    intro: 'Have a car but no one to drive it? Hire a verified Gora driver for your own car, paid by the hour.',
    photo: ['sedan'],
    badge: 'steering',
    serviceKey: 'hire_driver',
    highlights: [
      { title: 'Your car, our driver', text: 'A verified Gora captain drives your own car.' },
      { title: 'Paid by the hour', text: 'You see the hourly fare in the app before you book.' },
      { title: 'Now or later', text: 'Book a driver right away or schedule one for a date and time.' },
      { title: 'Extras shown first', text: 'Night, food or overnight charges set for your city are shown before you confirm.' },
    ],
    steps: [
      'Open Hire driver in the Gora Cabs app and set the pickup.',
      'Pick your car type and when you need the driver.',
      'Check the fare and confirm.',
      'Your driver arrives at the pickup; pay at the end.',
    ],
  },
]

export function serviceBySlug(slug: ServiceSlug): ServiceInfo {
  const s = SERVICES.find(x => x.slug === slug)
  if (!s) throw new Error(`Unknown service ${slug}`)
  return s
}

/** Safety features — each one exists in the apps today. */
export const SAFETY_FEATURES = [
  { title: 'Ride PIN', text: 'Every ride starts only with your 4-digit PIN. Share it after you have checked the vehicle number and are inside.' },
  { title: 'SOS button', text: 'In an emergency, tap SOS on the ride screen: call 112, share your live location with your emergency contacts and alert the Gora safety team.' },
  { title: 'Share your trip', text: 'Send a live tracking link to family or friends from the ride screen. They can follow the trip without the app.' },
  { title: 'Verified captains', text: 'Captains upload their Aadhaar, driving licence, RC and vehicle insurance. Gora’s team checks them before a captain can take rides, and an expired document stops a captain from going online.' },
  { title: 'Face check', text: 'Captains may be asked for a selfie during a shift to confirm the right person is driving.' },
  { title: 'Prefer a female driver', text: 'For cab rides you can ask for a female captain. If one is available nearby, your ride goes to her first.' },
  { title: 'Captain details up front', text: 'Before the pickup you see the captain’s name, photo, rating, vehicle model and number plate.' },
  { title: 'Lost something?', text: 'Open the trip in Your trips and tap Lost an item? to tell the captain right away.' },
]
