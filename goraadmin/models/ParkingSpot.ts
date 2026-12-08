import mongoose, { Schema } from 'mongoose'

// An airport, railway station or other place where a car pays to enter
// (admin: Zones → Airport & station parking; lib/parking). A booking whose
// pickup or drop is inside the area gets the fee on the rider's bill — all of
// it to the driver, like toll per km.
const ParkingSpotSchema = new Schema({
  name: { type: String, required: true },               // "Jodhpur Airport"
  kind: { type: String, enum: ['airport', 'railway', 'bus', 'other'], default: 'airport' },
  polygonPath: [{ lat: Number, lng: Number, _id: false }],
  pickupFee: { type: Number, default: 0 },              // ₹ when the ride starts here
  dropFee: { type: Number, default: 0 },                // ₹ when the ride ends here
  // true: the fees are the admin's default rates for this kind
  // (lib/parking feesOf); pickupFee / dropFee above are then not used.
  useDefaultFees: { type: Boolean, default: false },
  // Found on the map (lib/osm-places): the OpenStreetMap id ("W239937938"), so
  // the same place is not added twice. Empty for an area drawn by hand.
  osmId: { type: String, default: '' },
  source: { type: String, enum: ['drawn', 'map'], default: 'drawn' },
  // Vehicle type names it applies to; empty = every vehicle type.
  vehicleTypes: { type: [String], default: [] },
  isActive: { type: Boolean, default: true },
}, { timestamps: true })

export default mongoose.models.ParkingSpot || mongoose.model('ParkingSpot', ParkingSpotSchema)
