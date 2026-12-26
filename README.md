# Photo Hunt

A one-link web app for a photo-recreation scavenger hunt. Teams join with a code, see your photos, unlock hints over time, and submit their recreations. Afterward everyone votes from their phones while a presentation screen walks through each spot, and the app totals the scores.

It's two pieces: `index.html` (the whole app, hosted anywhere static) and a free Supabase project (database and photo storage). Setup takes about 30 minutes plus however long it takes to write hints.

## The three screens

All three use the same link.

| Address | Who uses it |
| --- | --- |
| `your-link/` | Teams during the hunt, and everyone during voting |
| `your-link/#admin` | You: start the hunt, open voting, show results, watch progress |
| `your-link/#show` | The big screen at the end (arrow keys move between spots) |

## Setup

### 1. Create the database

1. Sign up at supabase.com and create a new project (the free tier is plenty).
2. Open **SQL Editor**, paste all of `schema.sql`, and click **Run**. Run it once; running it a second time will complain that the rules already exist.
3. Change the admin PIN (it starts as `1234`) by running this in the SQL Editor:
   ```sql
   update public.game
      set admin_pin_hash = extensions.crypt('your-new-pin', extensions.gen_salt('bf'))
    where id = 1;
   ```

### 2. Add your photos, spots and hints

1. Go to **Storage**, open the `photos` bucket, create a folder called `originals`, and upload your photos (for example `spot-1.jpg`, `spot-2.jpg`).
2. Go to **Table Editor** and add rows:
   - **locations**: one row per photo. `sort` is the display order, `name` is what players see (for example "Spot 1", or a playful title that doesn't give it away), and `photo_path` is the path in the bucket, like `originals/spot-1.jpg`.
   - **hints**: up to five per spot, `level` 1 is the vaguest. `map_url` is optional (see hint ideas below).
   - **teams**: the schema adds three sample teams. Rename them, change colors, and set each `join_code` to something short and easy to type.

You can also edit the SEED DATA section at the bottom of `schema.sql` before running it.

### 3. Connect the app

In Supabase, open **Project Settings → API** (or **API Keys**) and copy the **Project URL** and the **anon** or **publishable** key. Paste both into the `CONFIG` block near the top of the script in `index.html`. That key is meant to be public; the database rules decide what it can do.

### 4. Put it online

The quickest route is Netlify Drop: go to app.netlify.com/drop and drag the `photo-hunt` folder onto the page. You'll get a public link in seconds. Cloudflare Pages, Vercel, or GitHub Pages work too. Each team phone just needs the link.

### 5. Do a practice run

Open the link on your phone, join a team, have the admin screen start a short hunt (say 5 minutes) with a 1-minute hint interval, submit a photo, use a hint, open voting, vote from a second phone, and show results. Then use **Reset game** on the admin screen to wipe the test data. Spots and teams are kept.

To test hints quickly, temporarily set `hint_interval_min` in the `game` table to 1, then set it back.

## On the day

1. Give each team its code. One dedicated phone per team is simplest, but any number of teammates can join with the same code and see the same progress.
2. On the admin screen, set the hunt length and tap **Start the hunt**. Team phones switch over automatically within about 15 seconds.
3. You can watch finds and hint use live, and push the end time out if needed.
4. When everyone's back, tap **Close hunt and open voting** and put `#show` on the big screen. Walk through each spot while people vote on their phones. Anyone can vote, not just team phones; they pick which team they were on so they can't vote for themselves.
5. Tap **Close voting and show results**. The `#show` screen now shows vote counts on each slide and the final leaderboard on the last slide.

## Scoring

The defaults live in the `game` table and you can change them before the event:

- `points_found` (10): for each spot a team finds
- `speed_bonus` ({5,3,1}): extra points for the first, second and third team to submit at a spot
- `hint_cost` (2): subtracted per hint used on a spot, only if the team finds it (a spot never scores below zero)
- `points_per_vote` (2): for each vote a team's recreation receives
- `hint_interval_min` (15): how often each team earns a hint token

Replacing a photo keeps the team's original submission time, so the speed bonus goes to whoever found it first. Since a team could submit a placeholder just to claim the time, the reveal is your referee: you can see every photo on the admin screen.

## Hint ideas

Teams earn one token every interval and spend it on any spot. Each spot's hints get more specific, so spending a second or third token on the same spot is how a stuck team zeroes in. A good three-level pattern:

1. **Zone**: a direction or neighborhood ("north of the river", "near the school district offices")
2. **Street**: the street or cross street it's on
3. **Map view**: a Google Maps link zoomed to the block, without a pin. Open Google Maps, move the view so the spot is near but not at the center, zoom to about 18, and copy the link (it looks like `https://www.google.com/maps/@38.589,-121.303,18z`)

Other fun options: a detail to look for that's outside the frame ("there's a red mailbox across the street"), or a cropped close-up from your original photo uploaded to `originals/` and linked as the `map_url`.

## Good to know

- Security is deliberately light. There are no accounts: team codes act as passwords, hints stay hidden until unlocked, and other teams' photos stay hidden until voting opens. A determined tinkerer with browser developer tools could still upload junk or vote from several devices. That's fine for a team event, but don't put anything sensitive in it.
- Photos are shrunk on the phone before upload (to about 1600 px), so uploads are quick on cellular. Supabase's free tier holds 1 GB of photos, far more than you'll need.
- When you're done, download any photos you want to keep from the `photos` bucket, then delete the Supabase project and the Netlify site.
