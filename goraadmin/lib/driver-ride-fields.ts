// The fields of a ride the DRIVER app may read for its own past rides: the
// ride list, the ride detail, earnings and the driver's ride invoice
// (GET /rides/driver/history, /rides/driver/earnings?from=…).
export const DRIVER_RIDE_FIELDS = [
  'status', 'service', 'vehicleType', 'tripType', 'cityFrom', 'cityTo', 'numPassengers',
  'riderName', 'riderId', 'pickupAddress', 'dropAddress', 'distance', 'duration',
  'fare', 'tip', 'totalFare', 'finalFare', 'hireFinalFare', 'deliveryFinalFare',
  'driverEarning', 'commissionAmount', 'commissionPercent', 'paymentMode', 'paymentStatus',
  'riderRating', 'driverRating', 'driverReview', 'tollCharge', 'autoToll', 'parkingCharge', 'parkingLines', 'waitingChargeTotal',
  'cancelledBy', 'cancellationReason', 'cancellationFee', 'cancelledFromStatus',
  // B12: the part of a cancellation fee taken from the rider's wallet, and
  // what the captain was credited out of the fee (lib/cancel-fee).
  'cancellationFeeWallet', 'cancellationDriverCredit',
  'createdAt', 'acceptedAt', 'arrivedAt', 'startedAt', 'completedAt', 'scheduledAt', 'departureAt', 'returnAt', 'updatedAt',
  // Driver app 1.5.3: full ride detail for every service + the invoice.
  'stops', 'multiStops', 'deliveryStops', 'rentalStops',
  'fareBreakdown', 'couponDiscount', 'pendingCoupon', 'couponReimbursed', 'amountDue',
  'paymentSwitchedToCash', 'splitCollected',
  'nightHaltCharge', 'emptyReturnCharge', 'endedAwayKm', 'actualDistance', 'outstationPhase',
  // Batch C3: round trip km counted so far, the km the fare covers, the extra.
  'rtDays', 'rtIncludedKm', 'rtExtraKmRate', 'rtGpsKm', 'rtExtraKm', 'rtExtraKmCharge',
  'packageHours', 'packageKm', 'extraHourRate', 'extraKmRate', 'nightChargeRental', 'actualHours', 'actualKm',
  'extraHoursCharge', 'extraKmCharge', 'rentalStartedAt', 'rentalEndedAt', 'extensions',
  'hireStartAt', 'hireEndAt', 'hireTotalHours', 'hirePerHour', 'hireStartedAt', 'hireActualHours', 'hireExtraHours', 'hireExtraCharge', 'transmission',
  'hireRates', 'hireNightCharge', 'hireFoodCharge', 'hireOvernightCharge',
  'senderName', 'receiverName', 'itemType', 'weightKg', 'packageSize', 'deliveryPhase', 'deliveryDistance', 'failReason', 'deliveredAt', 'codAmount', 'codCollected',
  'bookingFor', 'passengerName',
].join(' ')
