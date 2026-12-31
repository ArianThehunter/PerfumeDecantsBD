import type { OrderStatus } from '$lib/types/database';

export const MAX_QUANTITY_PER_ITEM = 20;

// Mirrors public.enforce_order_status(), which is what actually enforces it.
export const NEXT_ORDER_STATUSES: Record<OrderStatus, OrderStatus[]> = {
  pending: ['confirmed', 'cancelled'],
  confirmed: ['processing', 'cancelled'],
  processing: ['completed', 'cancelled'],
  completed: [],
  cancelled: []
};

// The order functions raise P0001 with text written for customers. Anything
// else is an internal error and must not be shown.
export function orderErrorMessage(
  error: { code?: string; message?: string } | null,
  fallback: string
): string {
  return error?.code === 'P0001' && error.message ? error.message : fallback;
}
