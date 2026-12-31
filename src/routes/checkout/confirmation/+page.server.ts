import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = async ({ url, locals, cookies }) => {
  const supabase = locals.supabase as any;
  const user = locals.user;

  const orderId = url.searchParams.get('id');
  if (!orderId) {
    throw error(400, 'Order ID is required');
  }

  // The buyer's browser holds the checkout key for 15 minutes after ordering.
  // After that, signed-in customers can still open their own order through RLS.
  const checkoutKey = cookies.get('placed_order_key');
  let order: any = null;

  if (checkoutKey) {
    const { data } = await supabase
      .rpc('get_placed_order', { p_order_id: orderId, p_checkout_key: checkoutKey })
      .maybeSingle();
    order = data;
  }
  if (!order && user) {
    const { data } = await supabase
      .from('orders')
      .select('id, user_id, order_number, status, total, payment_method, created_at')
      .eq('id', orderId)
      .eq('user_id', user.id)
      .maybeSingle();
    order = data;
  }

  if (!order) {
    throw error(404, 'Order not found');
  }

  return {
    order,
    isAuthenticated: !!user
  };
};
