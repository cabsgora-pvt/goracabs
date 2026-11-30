// Admin → Services on/off. A service switched off (ServiceConfig.isActive
// false) is neither quoted nor booked. No row, or isActive true/unset = on.
import ServiceConfig from '@/models/ServiceConfig'

export const SERVICE_OFF_MESSAGE = 'This service is not available right now. Please try another service.'

export async function isServiceOff(service: string): Promise<boolean> {
  try {
    const row: any = await ServiceConfig.findOne({ service }).select('isActive').lean()
    return row?.isActive === false
  } catch {
    return false
  }
}
