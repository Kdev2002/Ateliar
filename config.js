// Atelier site settings.
// Leave these empty and the site runs in demo mode (everything works, nothing is saved online).
// Fill them in after following README.md to switch on the real backend.
window.ATELIER_CONFIG = {
  // Supabase > Project Settings > API Keys
  supabaseUrl: '',  // e.g. 'https://abcdefgh.supabase.co'
  supabaseKey: '',  // the PUBLISHABLE key, starts with sb_publishable_ (safe to put in the browser)

  // Set to true after adding your Razorpay TEST keys in Vercel (see README step 5).
  payments: false
};
