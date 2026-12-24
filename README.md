# BayBack: setup guide

BayBack is rewards and service reminders for auto repair shops, sold as a monthly subscription. Any shop can sign up, get a 14-day free trial and run its own program. Each shop's customers are private to that shop.

**Tip:** you don't need to set up the separate Cartech version. Set up BayBack and make Cartech its first shop (Step 6). Cartech is free forever on the `comp` plan, and you're testing the real product every day.

## What's in the folder

| File | Who it's for | What it does |
|---|---|---|
| `docs/index.html` | Shop owners | Sales page with pricing and "Start free trial" |
| `docs/app.html` | Shop owners and staff | Sign up, create a shop, front desk, dashboard, program, team, trial and subscribe banner |
| `docs/join.html?s=SHOP` | A shop's customers | Sign-up page for one shop (reached from the shop's poster) |
| `docs/card.html` | A shop's customers | Their private rewards card |
| `docs/poster.html?s=SHOP` | Shop owners | Printable counter poster with the shop's QR code |
| `docs/admin.html` | You | Every shop, its usage, plan and monthly revenue |
| `docs/terms.html`, `docs/privacy.html` | Everyone | **Drafts.** Have a lawyer finish them before you charge anyone. |
| `supabase/schema.sql` | Setup only | Database, security rules, points logic, trials |

---

## Step 1: Database (Supabase)

1. Go to **supabase.com** and create a **New project** named `bayback`. Save the database password.
2. Open **SQL Editor > New query**, paste all of `supabase/schema.sql`, and click **Run**.
3. Open **Authentication** and find the sign-up settings (under **Sign In / Providers**, or **Providers > Email**):
   - **Allow new users to sign up:** ON. Shop owners sign themselves up.
   - **Confirm email:** ON.
4. Under **Authentication > URL Configuration**, set **Site URL** to your website address from Step 3 (come back after Step 3).

## Step 2: Connect the website

Open `docs/config.js` and fill in:

- `SUPABASE_URL` and `SUPABASE_ANON_KEY`, from **Project Settings > API**. Use the anon/public key, **never** `service_role`.
- `SUPPORT_EMAIL`, the address shops should write to.
- Leave the two Stripe links empty for now (Step 7).

## Step 3: Website (Netlify)

1. Go to **app.netlify.com/drop** and drag the **`docs`** folder onto the page.
2. Rename the site, for example `bayback`, which gives you `bayback.netlify.app`. Later you can connect your own domain, like `bayback.app`, under **Domain management**.
3. Go back and finish Step 1.4 with this address.

## Step 4: Make yourself the admin

1. Open `https://YOUR-SITE/app.html#signup` and create your account. Confirm your email, then sign in.
2. In Supabase **SQL Editor**, run this with your email:

```sql
insert into platform_admins select id from auth.users where email = 'you@example.com';
```

3. Open `https://YOUR-SITE/admin.html`. You'll see every shop that signs up.

## Step 5: Branded emails (recommended)

In Supabase, open **Authentication > Emails**:

- **Templates:** change the "Confirm signup" email to say BayBack.
- **SMTP settings:** the built-in sender is only for testing and has a low hourly limit. Before launch, connect a real sender (Resend, Postmark or SendGrid all have free tiers) so confirmation emails arrive reliably.

## Step 6: Cartech becomes shop #1

1. Signed in to `app.html`, at "Set up your shop", enter name `Cartech` and link `cartech`.
2. In `admin.html`, set Cartech's plan to **comp** (free forever) and click **Save**.
3. In **Program**, set your rewards, then **Print counter poster**.

## Step 7: Taking payments (Stripe)

The simple way to start, with no code:

1. Create a **Stripe** account. Under **Product catalog**, add two monthly products: *BayBack Starter $39* and *BayBack Pro $79*.
2. Create a **Payment Link** for each. Paste them into `config.js` as `STRIPE_LINK_STARTER` and `STRIPE_LINK_PRO`, then re-upload the `docs` folder.
3. Shops see **Subscribe** buttons in their trial banner. The link carries the shop's ID (`client_reference_id`) and the owner's email, so every payment in Stripe shows which shop paid.
4. When a payment comes in, open `admin.html`, set that shop's plan to `starter` or `pro`, and click **Save**. If a subscription is canceled or a payment fails, set the status to `past_due` or `canceled`.

While you have a handful of shops, this takes 30 seconds per sale. Once you pass about 10 paying shops, automate it with a Stripe webhook (a small Supabase Edge Function that sets the plan automatically). That's the next thing to build.

## How shops add staff

The employee signs up at `app.html#signup` and stops at "Set up your shop". The owner goes to **Program > Team** and adds their email. The employee taps **check again** and they're in. Staff can log jobs, redeem rewards and set reminders. Only owners can change the program, correct points, delete customers or manage the team.

## What happens when a trial ends

- The shop sees "Your trial has ended" with Subscribe buttons.
- Counter actions (adding points, redeeming, adding customers) are blocked until you set a paid plan.
- Customers' cards and the join page keep working, so the shop never looks broken to its customers.

## Before you charge your first shop

- [ ] Check that the name **BayBack** is clear: search **tmsearch.uspto.gov** for automotive and software classes, and buy the domain.
- [ ] Finish `terms.html` and `privacy.html` with a lawyer.
- [ ] Set up real email sending (Step 5).
- [ ] Turn on Supabase backups. Daily backups come with the paid Supabase plan ($25/mo), which is worth it once shops depend on you.
- [ ] Try the full flow on a phone: sign up a test shop, join as a customer, log a job, let the trial lapse (in admin, set the plan to trial and the status to past_due), then subscribe.

## Roadmap (next builds)

1. Stripe webhook: plans update automatically when shops pay or cancel.
2. Automatic reminder and birthday texts through Twilio, the main reason to choose Pro.
3. Shop logo and brand color on the card and poster.
4. Monthly "cars brought back" report emailed to each owner, which is the proof BayBack pays for itself.
