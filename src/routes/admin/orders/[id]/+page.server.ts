import { error, fail } from '@sveltejs/kit';
import type { PageServerLoad, Actions } from './$types';
import { logger } from '$lib/services/logger';
import { orderErrorMessage } from '$lib/utils/orders';

export const load: PageServerLoad = async ({ params, locals }) => {
  const supabase = locals.supabase;

  // Fetch order details
  const { data: order, error: orderErr } = await supabase
    .from('orders')
    .select('*')
    .eq('id', params.id)
    .single();

  if (orderErr || !order) {
    throw error(404, 'Order not found');
  }

  // Fetch items in order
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
  updateStatus: async ({ request, params, locals }) => {
    const supabase = locals.supabase as any;
    const formData = await request.formData();
    const status = formData.get('status') as string;

    if (!status) {
      return fail(400, { message: 'Status is required' });
    }

    const { error: statusErr } = await supabase.rpc('set_order_status', {
      p_order_id: params.id,
      p_status: status
    });

    if (statusErr) {
      if (statusErr.code !== 'P0001') console.error('Failed to update order status:', statusErr);
      return fail(statusErr.code === 'P0001' ? 400 : 500, {
        message: orderErrorMessage(statusErr, 'Could not update the status. Please try again.')
      });
    }

    // Log status update success
    logger.info(`Order status updated to ${status}`, { orderId: params.id, status });

    return { success: true };
  }
};
