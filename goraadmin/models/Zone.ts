import mongoose, { Schema } from 'mongoose'
const PricingSchema = new Schema({
  vehicleTypeId: { type: Schema.Types.ObjectId, ref: 'VehicleType' },
  vehicleTypeName: String,
  service: { type: String, enum: ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'] },
  baseFare: Number,
  perKm: Number,
  perMin: Number,
  perHour: { type: Number, default: 0 },   // used by hire-a-driver pricing
  hireReturnCharge: { type: Number, default: 0 }, // one-way: flat ₹ for driver's return journey
  // Hire-a-driver extras added to the bill at the end (lib/ride-extras), 0 = none:
  hireNightCharge: { type: Number, default: 0 },     // ₹ once if any part of the hire is 10 PM–6 AM
  hireOvertimePerHour: { type: Number, default: 0 }, // ₹/hour beyond the booked hours (0 = perHour)
  hireFoodPerDay: { type: Number, default: 0 },      // ₹ per started day for a hire of 8+ hours
  hireOvernightCharge: { type: Number, default: 0 }, // ₹ per night the hire runs past midnight
  perKg: { type: Number, default: 0 },      // used by delivery pricing (₹ per kg of parcel weight)
  minFare: Number,
  commissionPercent: { type: Number, default: 20 },
  isActive: { type: Boolean, default: true },
  // Outstation-only extras (ignored for taxi / rental / delivery)
  nightHaltCharge:   { type: Number, default: 0 }, // ₹ per night (round-trip only)
  emptyReturnPercent:{ type: Number, default: 0 }, // % of one-way fare added back for one-way (driver returns empty)
  // Outstation per-hour (time) charge + separate round-trip rates (fall back to one-way if 0)
  outPerHour:  { type: Number, default: 0 },  // ₹ per hour of travel (one way)
  rtBaseFare:  { type: Number, default: 0 },  // round-trip base fare
  rtPerKm:     { type: Number, default: 0 },  // round-trip per km
  rtPerHour:   { type: Number, default: 0 },  // round-trip per hour
  // Ola-style outstation inclusions
  kmLimitPerDay:  { type: Number, default: 0 }, // included km per day (0 = unlimited / not shown)
  // Round trip: charged for at least this many km per day of the trip
  // (lib/round-trip, like Rapido). 0 = off.
  rtMinKmPerDay:  { type: Number, default: 0 },
  extraKmRate:    { type: Number, default: 0 }, // ₹ per km beyond the included limit
  driverAllowance:{ type: Number, default: 0 }, // ₹ per day driver bata
  gstPercent:     { type: Number, default: 0 }, // GST % applied on fare
  // ₹ per km of toll added to the rider's bill (lib/toll; taxi, parcel,
  // outstation). 0 = none. No commission on it — the driver gets all of it.
  tollPerKm: { type: Number, default: 0 },
  // Cancellation fee for this vehicle + service in this zone (lib/cancel-fee);
  // null = the service's fee (Admin → Services). Super admin only.
  cancellationFee: { type: Number, default: null },
  // The super admin's fares, kept when a zone admin first edits this row, so
  // a zone admin's changes are limited relative to them (zone-admin pricing).
  adminRef: { type: Schema.Types.Mixed, default: undefined },
})
// Rental packages — multiple per vehicle per zone (e.g. Economy 4hr/40km, Economy 8hr/80km)
const RentalPackageSchema = new Schema({
  vehicleTypeId: { type: Schema.Types.ObjectId, ref: 'VehicleType' },
  vehicleTypeName: String,
  hours: { type: Number, default: 4 },          // included hours
  km: { type: Number, default: 40 },            // included km
  basePrice: { type: Number, default: 0 },      // flat package price
  extraHourRate: { type: Number, default: 0 },  // ₹ per extra hour
  extraKmRate: { type: Number, default: 0 },    // ₹ per extra km
  nightCharge: { type: Number, default: 0 },    // ₹ if booking spans night
  commissionPercent: { type: Number, default: 20 },
  isActive: { type: Boolean, default: true },
  adminRef: { type: Schema.Types.Mixed, default: undefined },  // see PricingSchema.adminRef
})
const ZoneSchema = new Schema({
  name: String,
  city: String,
  type: { type: String, enum: ['city','airport','outskirts','industrial','ithub'], default: 'city' },
  isActive: { type: Boolean, default: true },
  polygonPath: [{ lat: Number, lng: Number }],
  centerLat: { type: Number, default: 23.0225 },
  centerLng: { type: Number, default: 72.5714 },
  pricing: [PricingSchema],
  // Bumped by every write to `pricing` (super admin Save All / row save, zone
  // admin edits). The pricing page sends the version it loaded; a Save All
  // over a version that moved on is refused (409) instead of undoing them.
  pricingVersion: { type: Number, default: 0 },
  rentalPackages: [RentalPackageSchema],
  peakZoneRadius: { type: Number, default: 0 },
  peakZoneDuration: { type: Number, default: 0 },
  peakZoneRideCount: { type: Number, default: 0 },
  distancePricePercentage: { type: Number, default: 0 },
  maximumDistance: { type: Number, default: 0 },
  maximumOutstationDistance: { type: Number, default: 0 },
  // Helpline shown to riders in this zone; set by the zone admin.
  supportPhone: { type: String, default: '' },
}, { timestamps: true })
export default mongoose.models.Zone || mongoose.model('Zone', ZoneSchema)
