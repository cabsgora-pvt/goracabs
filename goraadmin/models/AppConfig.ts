import mongoose, { Schema } from 'mongoose'

// Single config document per app ("user" / "driver"). Holds all the content the
// app used to hardcode, so admins can manage it from the dashboard.
const BannerSchema = new Schema({
  title: String, subtitle: String, imageUrl: String, color: { type: String, default: '#1C2656' }, link: String,
  isActive: { type: Boolean, default: true }, sortOrder: { type: Number, default: 0 },
}, { _id: false })

const OfferSchema = new Schema({
  title: String, desc: String, imageUrl: String, isActive: { type: Boolean, default: true },
  // Optional coupon the rider can apply at booking, and the last day it shows.
  couponCode: { type: String, default: '' },
  validTill: { type: Date, default: null },
}, { _id: false })

const CouponSchema = new Schema({
  code: String,
  discountType: { type: String, enum: ['flat', 'percent'], default: 'flat' },
  value: { type: Number, default: 0 },        // ₹ for flat, % for percent
  maxDiscount: { type: Number, default: 0 },  // cap for percent (0 = no cap)
  minFare: { type: Number, default: 0 },      // min fare to apply
  service: { type: String, default: 'all' },  // all | taxi | outstation | rental | hire_driver | delivery
  desc: String,
  isActive: { type: Boolean, default: true },
  expiry: Date,
}, { _id: false })

const PlaceSchema = new Schema({
  name: String, address: String, lat: Number, lng: Number,
}, { _id: false })

const FaqSchema = new Schema({ q: String, a: String }, { _id: false })

const WhyUsSchema = new Schema({ icon: String, title: String, desc: String }, { _id: false })

// One rider home service tile (lib/service-tiles: keys, validation). Empty
// list = the app keeps its bundled tiles; imageUrl '' = the bundled image.
const ServiceTileSchema = new Schema({
  key: String, label: String, imageUrl: String, active: { type: Boolean, default: true },
  bgColor: { type: String, default: '' },   // '#RRGGBB'; '' = the app's soft blue
}, { _id: false })

// A parcel size the rider picks (lib/parcel-sizes: defaults, validation).
const ParcelSizeSchema = new Schema({
  key: String, label: String, maxKg: Number, note: String,
}, { _id: false })

const AppConfigSchema = new Schema({
  app: { type: String, enum: ['user', 'driver'], default: 'user', unique: true },
  banners: { type: [BannerSchema], default: [] },
  offers: { type: [OfferSchema], default: [] },
  coupons: { type: [CouponSchema], default: [] },
  places: { type: [PlaceSchema], default: [] },
  faqs: { type: [FaqSchema], default: [] },
  whyChooseUs: { type: [WhyUsSchema], default: [] },
  services: { type: [ServiceTileSchema], default: [] },
  // Parcel package sizes; empty = DEFAULT_PARCEL_SIZES (GET always serves a list).
  parcel: {
    sizes: { type: [ParcelSizeSchema], default: [] },
  },
  support: {
    phone: { type: String, default: '' },
    email: { type: String, default: '' },
    whatsapp: { type: String, default: '' },
    address: { type: String, default: '' },
  },
  referral: {
    // OFF until the admin turns it on; the rider app hides Refer & Earn while off.
    enabled: { type: Boolean, default: false },
    rewardAmount: { type: Number, default: 100 },
    message: { type: String, default: 'Invite friends and earn rewards' },
  },
  version: {
    latestVersion: { type: String, default: '1.0.0' },
    minVersion: { type: String, default: '1.0.0' },
    forceUpdate: { type: Boolean, default: false },
    message: { type: String, default: '' },
    // Play Store / App Store link the update prompt opens.
    storeUrl: { type: String, default: '' },
  },
  // Per platform (C1): { android: V, ios: V }, V = the fields of `version`.
  // Unset on older docs: GET fills android from `version` and ios with the
  // defaults (lib/app-versions). `version` is kept equal to versions.android.
  versions: { type: Schema.Types.Mixed, default: undefined },
}, { timestamps: true })

// Dev hot reload re-runs this file with a changed schema while mongoose keeps
// the old model (which would silently drop new fields such as `services`).
if (process.env.NODE_ENV !== 'production' && mongoose.models.AppConfig) mongoose.deleteModel('AppConfig')
export default mongoose.models.AppConfig || mongoose.model('AppConfig', AppConfigSchema)
