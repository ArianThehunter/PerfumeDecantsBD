import { error, fail } from '@sveltejs/kit';
import type { PageServerLoad, Actions } from './$types';
import { logger } from '$lib/services/logger';
import { orderErrorMessage } from '$lib/utils/orders';

export const load: PageServerLoad = async ({ params, locals }) => {
  const supabase = locals.supabase as any;
  const user = locals.user;

  if (!user) {
    throw error(401, 'Unauthorized');
  }

  // Load order details
  const { data: order, error: orderErr } = await supabase
    .from('orders')
    .select('*')
    .eq('id', params.id)
    .single();

  if (orderErr || !order) {
    throw error(404, 'Order not found');
  }

  // Check if order belongs to user or user is admin
  const { data: profile } = await supabase
    .from('profiles')
    .select('role')
    .eq('id', user.id)
    .single();

  const isAdmin = profile?.role === 'admin';
  if (order.user_id !== user.id && !isAdmin) {
    throw error(403, 'Forbidden');
  }

  // Load items in order
  const { data: items } = await supabase
    .from('order_items')
    .select('*')
    .eq('order_id', order.id);

  return {
    order,
    items: items || []
  };
};

export const actions: Actions = {
  cancelOrder: async ({ params, locals }) => {
    const supabase = locals.supabase as any;
    const user = locals.user;

    if (!user) {
      return fail(401, { message: 'Unauthorized' });
    }

    // The database checks ownership and status, and returns the stock.
    const { error: cancelErr } = await supabase.rpc('cancel_order', { p_order_id: params.id });

    if (cancelErr) {
      if (cancelErr.code !== 'P0001') console.error('Failed to cancel order:', cancelErr);
      return fail(cancelErr.code === 'P0001' ? 400 : 500, {
        message: orderErrorMessage(cancelErr, 'Could not cancel order. Please try again.')
      });
    }

    // Log order cancellation success
    logger.info('Order cancelled by customer', { orderId: params.id }, user.id, user.email);

    return { success: true };
  }
};
