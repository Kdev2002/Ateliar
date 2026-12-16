# Atelier: artist portfolio and shop (learning project)

A working online gallery for one artist: browse artworks, buy with a real Razorpay checkout in **test mode** (no real money moves), request a custom commission, track orders and commissions, send messages, and manage everything from a private admin page.

Everything here runs on free plans:

| Part | Service | Free plan notes |
|---|---|---|
| Website hosting and payment functions | Vercel (Hobby) | Hobby is for personal, non-commercial projects. Fine for a portfolio or learning project; a real shop would need Vercel Pro. |
| Database, admin login, image uploads | Supabase (Free) | A free project is paused after a week with no database activity. Open the dashboard and press Restore if that happens. |
| Payments | Razorpay (Test mode) | Test mode needs no KYC and no fees. Customers see the real Razorpay window, but no money is charged. |

---

## What's in the folder

```
index.html            the public website
admin.html            the private admin page (yoursite.vercel.app/admin.html)
js/config.js          your Supabase URL, key and payment switch
images/               artworks, artist photo, room photo, brush strokes
api/create-order.js   starts a Razorpay test payment (runs on Vercel)
api/verify-payment.js confirms the payment is genuine and marks the order paid
api/_lib.js           shared helper for the two functions above
supabase/schema.sql   creates the database tables, security rules and starting artworks
```

The site also works with no setup at all: open `index.html` and everything runs in **demo mode** (nothing is saved online). Follow the steps below to switch on the real backend.

---

## Step 1: Put the code on GitHub

1. Create a free account at github.com if you don't have one.
2. Click **New repository**, name it `atelier`, keep it Public or Private, and click **Create repository**.
3. On the new repository page, click **uploading an existing file**, drag in everything from this folder (keep the folder structure), and click **Commit changes**.

## Step 2: Create the Supabase database

1. Go to supabase.com, sign up free, and click **New project**. Pick any name, set a database password, choose the region closest to you (for India: Mumbai), and create it.
2. When it's ready, open **SQL Editor** in the left menu, click **New query**, paste the whole of `supabase/schema.sql`, and click **Run**. You should see "Success". This creates the tables, the security rules, the two image storage buckets, and the 10 starting artworks.

## Step 3: Create your admin login

1. In Supabase, go to **Authentication > Users > Add user > Create new user**. Enter your email and a password, tick **Auto Confirm User**, and create it.
2. Go back to **SQL Editor** and run this line, with your own email:
   ```sql
   insert into public.admins (email) values ('you@example.com') on conflict do nothing;
   ```
3. Recommended: in **Authentication > Sign In / Providers**, turn off **Allow new users to sign up**, so nobody else can create an account.

Only emails listed in the `admins` table can see orders, commissions and messages, even if someone else manages to sign in.

## Step 4: Connect the website to Supabase

1. In Supabase, open **Project Settings > API Keys**. Copy:
   - the **Project URL** (also shown on the project's home page, looks like `https://abcdefgh.supabase.co`)
   - the **Publishable key** (starts with `sb_publishable_`)
   - the **Secret key** (starts with `sb_secret_`). Keep this one private: it only goes into Vercel in step 6, never into the website code.
2. On GitHub, open `js/config.js`, click the pencil icon, and fill in:
   ```js
   supabaseUrl: 'https://abcdefgh.supabase.co',
   supabaseKey: 'sb_publishable_xxxxxxxx',
   payments: false
   ```
   Click **Commit changes**. (The publishable key is meant to be public; the security rules from step 2 protect your data.)

## Step 5: Get Razorpay test keys

1. Sign up at razorpay.com. You do **not** need to finish KYC for test mode.
2. In the Razorpay Dashboard, make sure the toggle at the top says **Test Mode**.
3. Go to **Account & Settings > API Keys > Generate Key**. Download or copy the **Key ID** (starts with `rzp_test_`) and the **Key Secret**. The secret is only shown once.

## Step 6: Deploy on Vercel

1. Go to vercel.com and sign up with your GitHub account (free Hobby plan).
2. Click **Add New > Project**, choose your `atelier` repository, and click **Import**. Leave Framework Preset as **Other** and all build settings empty.
3. Open **Environment Variables** and add these four:

   | Name | Value |
   |---|---|
   | `SUPABASE_URL` | your Supabase Project URL |
   | `SUPABASE_SECRET_KEY` | your Supabase secret key (`sb_secret_...`) |
   | `RAZORPAY_KEY_ID` | your Razorpay test Key ID (`rzp_test_...`) |
   | `RAZORPAY_KEY_SECRET` | your Razorpay test Key Secret |

4. Click **Deploy**. In about a minute you get a link like `https://atelier-yourname.vercel.app`.
5. Back on GitHub, edit `js/config.js` again and change `payments: false` to `payments: true`. Commit. Vercel redeploys automatically within a minute.

You're live.

---

## Try the full flow

1. **Shop:** open your site, add a painting to the cart, check out with your details, and press **Pay**. The Razorpay test window opens. Pay with a test card or test UPI from Razorpay's test details page (search "Razorpay test card details"); any future expiry date and any CVV work for test cards. You'll get an order code like `ORD-1A2B3C`.
2. **Track:** paste that code on the **Track order** page and you'll see it marked as paid.
3. **Commission:** fill in the 6-step commission form and get a code like `ATL-4D5E6`.
4. **Admin:** go to `/admin.html`, sign in, and you'll see the order (status **paid**, with the test payment ID), the commission and any messages. Change the commission's stage or add a note, then check **Track order** again: the customer view updates.
5. **Artworks:** in admin, add a new artwork with a photo. It appears on the site straight away.

---

## How it works (for your portfolio write-up)

- **Prices can't be faked.** The browser only sends the artwork IDs; the database function `create_order` looks up the real prices and adds shipping (free above ₹20,000, otherwise ₹500).
- **Payments can't be faked.** `api/create-order.js` creates the Razorpay order using the amount from the database. After payment, `api/verify-payment.js` checks Razorpay's signature with your secret key before marking the order paid. The secret keys only exist on Vercel's servers.
- **Data is protected by Row Level Security.** Visitors can read published artworks, send messages and upload commission reference photos, but they can't read anyone's orders, commissions or messages. Customers look up their own order or commission only through its code, and only safe fields are returned. Everything else needs an admin login.
- **Demo mode fallback.** If `js/config.js` is empty, the site still works fully in the browser, so you can open it anywhere to show the design.

## Common problems

- **"Admin not set up yet"**: `js/config.js` is still empty, or Vercel hasn't redeployed since you changed it.
- **"This account is not an admin"**: add your email to the `admins` table (step 3).
- **Payment button says "Place order" instead of "Pay"**: `payments` is still `false` in `js/config.js`.
- **"Server is missing the ... setting"**: an environment variable is missing in Vercel. Add it under Settings > Environment Variables, then redeploy (Deployments > ⋯ > Redeploy).
- **Site shows the built-in artworks, not your edits**: check the Supabase URL and key in `js/config.js`, and open the browser console for errors.
- **Everything stopped working after a quiet week**: the free Supabase project was paused. Open the Supabase dashboard and restore it.

## Switching to real payments later

Only if this ever becomes a real shop: complete Razorpay KYC, switch the dashboard to Live mode and generate live keys, replace the two Razorpay variables in Vercel, and move to Vercel Pro (the Hobby plan doesn't allow commercial use). Live payments carry Razorpay's per-transaction fee.
