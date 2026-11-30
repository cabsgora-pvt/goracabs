import mongoose, { Schema } from 'mongoose'
const BannerSchema = new Schema({
  title: String,
  imageUrl: String,
  // 'home' = the rider home's "Offers for you"; 'popup' = an image shown once
  // when the app opens (lib/banner-fields, GET /api/banners/popup).
  targetScreen: { type: String, enum: ['home', 'promo', 'splash', 'popup'], default: 'home' },
  // Popups: which app shows it, between which dates, and how often.
  app: { type: String, enum: ['user', 'driver', 'both'], default: 'user' },
  startsAt: { type: Date, default: null },
  endsAt: { type: Date, default: null },
  showEvery: { type: String, enum: ['open', 'day', 'once'], default: 'day' },
  buttonText: { type: String, default: '' },
  linkUrl: String,
  isActive: { type: Boolean, default: true },
  sortOrder: { type: Number, default: 0 },
  color: { type: String, default: '#1565C0' },
}, { timestamps: true })
export default mongoose.models.Banner || mongoose.model('Banner', BannerSchema)
