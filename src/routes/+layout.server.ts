import type { LayoutServerLoad } from './$types';

export const load: LayoutServerLoad = async ({ locals }) => {
  const user = locals.user;
  const supabase = locals.supabase;

  // Load general settings
  const { data: settingsData } = await supabase
    .from('settings')
    .select('*');

  const settings: Record<string, any> = {};
  if (settingsData) {
    settingsData.forEach((row: any) => {
      settings[row.key] = row.value;
    });
  }

  return {
    // Serialized into the page HTML: never return the session or its tokens here
    user: user ? { id: user.id, email: user.email } : null,
    settings
  };
};
