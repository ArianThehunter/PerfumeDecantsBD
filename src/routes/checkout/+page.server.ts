import { fail, redirect } from '@sveltejs/kit';
import type { PageServerLoad, Actions } from './$types';
import { logger } from '$lib/services/logger';
import { orderErrorMessage } from '$lib/utils/orders';

export const load: PageServerLoad = async ({ locals }) => {
  const supabase = locals.supabase as any;
  const user = locals.user;

  // Sent back with the order so a double click or retry cannot place it twice.
  const checkoutKey = crypto.randomUUID();

  if (!user) {
    return {
      checkoutKey,
      addresses: [],
      profile: null
    };
  }

  // Load saved addresses
  const { data: addresses } = await supabase
    .from('addresses')
    .select('*')
    .eq('user_id', user.id)
    .order('is_default', { ascending: false });

  // Load profile
  const { data: profile } = await supabase
    .from('profiles')
    .select('*')
    .eq('id', user.id)
    .single();

  return {
    checkoutKey,
    addresses: addresses || [],
    profile
  };
};

export const actions: Actions = {
  placeOrder: async ({ request, locals, cookies }) => {
    const supabase = locals.supabase as any;
    const user = locals.user;

    const formData = await request.formData();
    const addressId = formData.get('addressId') as string;
    const paymentMethod = formData.get('paymentMethod') as string;
    const notesInput = formData.get('notes') as string;
    const transactionId = formData.get('transactionId') as string;
    const cartItemsJson = formData.get('cartItems') as string;
    const checkoutKey = formData.get('checkoutKey') as string;

    if (!/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(checkoutKey ?? '')) {
      return fail(400, { message: 'Your checkout has expired. Please refresh the page and try again.' });
    }

    // Parse cart items
    let cartItems: any[] = [];
    try {
      cartItems = JSON.parse(cartItemsJson);
    } catch (e) {
      return fail(400, { message: 'Invalid cart details' });
    }

    if (!Array.isArray(cartItems) || cartItems.length === 0) {
      return fail(400, { message: 'Your shopping cart is empty' });
    }

    // Resolve shipping address
    let shippingAddress = {};

    if (user && addressId && addressId !== 'new') {
      const { data: addr } = await supabase
        .from('addresses')
        .select('*')
        .eq('id', addressId)
        .eq('user_id', user.id)
        .single();
      
      if (addr) {
        shippingAddress = {
          full_name: addr.full_name,
          phone: addr.phone,
          email: user.email,
          address_line_1: addr.address_line_1,
          address_line_2: addr.address_line_2,
          city: addr.city,
          district: addr.district || '',
          postal_code: addr.postal_code
        };
      } else {
        return fail(400, { message: 'Selected address not found' });
      }
    } else {
      // Manual entry address or Guest checkout
      const fullName = formData.get('fullName') as string;
      const phone = formData.get('phone') as string;
      const addressLine1 = formData.get('addressLine1') as string;
      const addressLine2 = formData.get('addressLine2') as string;
      const city = formData.get('city') as string;
      const district = formData.get('district') as string;
      const postalCode = formData.get('postalCode') as string;
      const guestEmail = formData.get('guestEmail') as string;

      // Validate email for guest checkouts
      const orderEmail = user ? user.email : guestEmail;
      if (!orderEmail) {
        return fail(400, { message: 'Email address is required for checkout.' });
      }

      const emailRegex = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
      if (!emailRegex.test(orderEmail)) {
        return fail(400, { message: 'Please provide a valid email address.' });
      }

      // Mandatory validation checks
      if (!fullName || !phone || !addressLine1 || !city || !district) {
        return fail(400, { message: 'Full Name, Phone Number, Address Line 1, City, and District are mandatory fields.' });
      }

      // Phone number format validation: exactly 11 digits, starts with 01, numbers only
      const phoneRegex = /^01\d{9}$/;
      if (!phoneRegex.test(phone)) {
        return fail(400, { message: 'Phone number must start with 01 and contain exactly 11 digits.' });
      }

      shippingAddress = {
        full_name: fullName,
        phone: phone,
        email: orderEmail,
        address_line_1: addressLine1,
        address_line_2: addressLine2 || null,
        city: city,
        district: district,
        postal_code: postalCode
      };
    }

    // Prices, stock, delivery fee and totals are all decided by the database.
    const { data: placed, error: orderErr } = await supabase
      .rpc('place_order', {
        p_checkout_key: checkoutKey,
        p_items: cartItems.map((item) => ({
          product_id: item?.product_id,
          size: item?.size ?? null,
          quantity: item?.quantity
        })),
        p_payment_method: paymentMethod,
        p_address: shippingAddress,
        p_payment_reference: transactionId || null,
        p_notes: notesInput || null
      })
      .single();

    if (orderErr || !placed) {
      const message = orderErrorMessage(orderErr, 'Failed to place order. Please try again.');
      if (orderErr?.code !== 'P0001') console.error('Failed to place order:', orderErr);
      return fail(orderErr?.code === 'P0001' ? 400 : 500, { message });
    }

    logger.info('Order placed successfully', {
      orderId: placed.id,
      orderNumber: placed.order_number,
      total: placed.total,
      paymentMethod
    }, user?.id || null, user?.email || (shippingAddress as any).email);

    cookies.set('placed_order_key', checkoutKey, {
      path: '/',
      httpOnly: true,
      secure: true,
      sameSite: 'strict',
      maxAge: 60 * 15 // 15 minutes
    });

    throw redirect(303, `/checkout/confirmation?id=${placed.id}`);
  }
};
