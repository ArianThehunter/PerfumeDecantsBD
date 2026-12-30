// Shown to customers only. The charged fee comes from public.delivery_fee()
// in the database (migration 014); keep the two in step.
export const DELIVERY_FEE_DHAKA = 80;
export const DELIVERY_FEE_OUTSIDE = 140;

export function getDeliveryFee(city?: string | null, district?: string | null): number {
  const isDhaka = (value?: string | null) => value?.trim().toLowerCase() === 'dhaka';
  return isDhaka(city) && isDhaka(district) ? DELIVERY_FEE_DHAKA : DELIVERY_FEE_OUTSIDE;
}
