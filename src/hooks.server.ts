import { createServerClient } from '@supabase/ssr';
import { type Handle, type HandleServerError, redirect } from '@sveltejs/kit';
import { PUBLIC_SUPABASE_URL, PUBLIC_SUPABASE_ANON_KEY } from '$env/static/public';
import type { Database } from '$lib/types/database';
import { logger } from '$lib/services/logger';

export const handle: Handle = async ({ event, resolve }) => {
  // Create Supabase client for this request
  event.locals.supabase = createServerClient<Database>(
    PUBLIC_SUPABASE_URL,
    PUBLIC_SUPABASE_ANON_KEY,
    {
      global: { fetch: event.fetch },
      cookies: {
        getAll: () => event.cookies.getAll(),
        setAll: (cookiesToSet) => {
          cookiesToSet.forEach(({ name, value, options }) => {
            event.cookies.set(name, value, {
              ...options,
              path: '/'
            });
          });
        }
      }
    }
  );

  // Helper to safely get session
  event.locals.safeGetSession = async () => {
    const {
      data: { session }
    } = await event.locals.supabase.auth.getSession();

    if (!session) {
      return { session: null, user: null };
    }

    // Verify the user with getUser() for security against forged sessions
    const {
      data: { user },
      error
    } = await event.locals.supabase.auth.getUser();

    if (error) {
      return { session: null, user: null };
    }

    return { session, user };
  };

  // Read before getSession(), which can clear an expired auth cookie
  const hasAuthCookie = event.cookies.getAll().some(({ name }) => /^sb-.+-auth-token/.test(name));

  // Get session for all requests
  const { session, user } = await event.locals.safeGetSession();
  event.locals.session = session;
  event.locals.user = user;

  // Protect admin routes
  if (event.url.pathname.startsWith('/admin')) {
    if (!user) {
      throw redirect(303, '/auth/login?redirect=/admin');
    }

    // The database role is the only source of admin access
    const { data: profile } = await event.locals.supabase
      .from('profiles')
      .select('role')
      .eq('id', user.id)
      .single();

    if (profile?.role !== 'admin') {
      throw redirect(303, '/');
    }
  }

  // Protect account routes
  if (event.url.pathname.startsWith('/account')) {
    if (!user) {
      throw redirect(303, '/auth/login?redirect=' + event.url.pathname);
    }
    // Redirect admin user to admin portal
    if (user.email === 'admin@perfumedecantsbd.com') {
      throw redirect(303, '/admin');
    }
  }

  const response = await resolve(event, {
    filterSerializedResponseHeaders(name) {
      return name === 'content-range' || name === 'x-supabase-api-version';
    }
  });

  // Page data includes the signed-in user, so only signed-out responses may be
  // stored in shared caches. Vary keeps signed-in visitors off the cached copy.
  if (hasAuthCookie || user) {
    response.headers.set('Cache-Control', 'private, no-store');
  } else if (response.headers.get('Cache-Control')?.includes('public')) {
    response.headers.append('Vary', 'Cookie');
  }

  // Apply enterprise-grade security headers to all HTTP responses
  response.headers.set('X-Content-Type-Options', 'nosniff');
  response.headers.set('X-Frame-Options', 'DENY');
  response.headers.set('Referrer-Policy', 'strict-origin-when-cross-origin');
  response.headers.set('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
  response.headers.set('Strict-Transport-Security', 'max-age=31536000; includeSubDomains; preload');

  return response;
};

// Global server error handling and structured audit logging
export const handleError: HandleServerError = async ({ error, event, status, message }) => {
  const errorId = crypto.randomUUID();
  const userId = event.locals?.user?.id || null;
  const userEmail = event.locals?.user?.email || null;

  logger.error('Unhandled server error', error, {
    errorId,
    status,
    url: event.url.toString(),
    method: event.request.method
  }, userId, userEmail);

  return {
    message: status === 404 ? 'Page not found' : 'An internal server error occurred',
    errorId
  };
};
