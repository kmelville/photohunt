# Photo Hunt

A one-link web app for a photo-recreation scavenger hunt. Teams join with a code, see your photos, unlock hints over time, and submit their recreations. Afterward everyone votes from their phones while a presentation screen walks through each spot, and the app totals the scores.

It's two pieces: `index.html` (the whole app, hosted anywhere static) and a free Supabase project (database and photo storage). You manage spots, map hints, teams, and settings from the app's admin screen. Setup takes about 30 minutes plus however long it takes to write hints.

## The three screens

All three use the same link.

| Address | Who uses it |
| --- | --- |
| `your-link/` | Teams during the hunt, and everyone during voting |
| `your-link/#admin` | You: set up spots, hints and teams; start the hunt, open voting, show results, watch progress |
| `your-link/#show` | The big screen at the end (arrow keys move between spots) |

## Setup

### 1. Create the database

1. Sign up at supabase.com and create a new project (the free tier is plenty).
2. Open **SQL Editor**, paste all of `schema.sql`, and click **Run**. Run it once; running it a second time will complain that the rules already exist.
3. Open your app's `#admin` page later (step 4) and change the admin PIN from `1234` on the **Settings** tab.

**Already set up an earlier version?** Run the upgrade scripts you haven't run yet, in order, instead of starting over: `upgrade.sql` (map hints and admin editing), then `upgrade-2.sql` (open voting), then `upgrade-3.sql` (Reset game fix), then `upgrade-4.sql` (play area), then `upgrade-5.sql` (vote points by placement). They keep your data.

### 2. Add spots, hints and teams (on the admin screen)

Everything is done from `your-link/#admin` once the app is online (steps 3 and 4), so you never need to edit the database.

- **Spots and hints**: click **Add a spot**, give it a name and order, and choose the photo. If the photo has location data, the pin drops onto the map automatically; otherwise click the map where you stood, or paste coordinates from Google Maps, and drag the pin to fine-tune. Each spot starts with two map hints, a 200 m circle and then a 50 m circle. Each circle is placed at random so the spot is inside it but not at the center. You can resize them, add an optional note, move a circle, or add up to five hints.
- **Play area**: click around the edge of the area to draw an outline, and add an optional note. Teams see it while they wait and from a **Play area** panel during the hunt, and it's drawn faintly behind each hint circle. The editor warns you if a spot falls outside the outline.
- **Teams**: the schema adds three sample teams. Rename them, pick colors, and set short codes on the **Teams** tab.
- **Settings**: game title, hint timing, and point values.

### 3. Connect the app

In Supabase, open **Project Settings → API** (or **API Keys**) and copy the **Project URL** and the **anon** or **publishable** key. Paste both into the `CONFIG` block near the top of the script in `index.html`. That key is meant to be public; the database rules decide what it can do.

### 4. Put it online

The quickest route is Netlify Drop: go to app.netlify.com/drop and drag the `photo-hunt` folder onto the page. You'll get a public link in seconds. Cloudflare Pages, Vercel, or GitHub Pages work too. Each team phone just needs the link.

### 5. Do a practice run

Open the link on your phone, join a team, have the admin screen start a short hunt (say 5 minutes) with a 1-minute hint interval, submit a photo, use a hint, open voting, vote from a second phone, and show results. Then use **Reset game** on the admin screen to wipe the test data. Spots and teams are kept.

To test hints quickly, temporarily set **Minutes per hint token** to 1 on the Settings tab, then set it back.

## On the day

1. Give each team its code. One dedicated phone per team is simplest, but any number of teammates can join with the same code and see the same progress.
2. On the admin screen, set the hunt length and tap **Start the hunt**. Team phones switch over automatically within about 15 seconds.
3. You can watch finds and hint use live, and push the end time out if needed.
4. When everyone's back, tap **Close hunt and open voting** and put `#show` on the big screen. Walk through each spot while people vote on their phones. Anyone with the link can vote, one vote per spot per phone, for any photo, including their own team's.
5. Tap **Close voting and show results**. The `#show` screen now shows vote counts on each slide and the final leaderboard on the last slide.

## Scoring

The defaults are on the admin screen's **Settings** tab:

- `points_found` (10): for each spot a team finds
- `speed_bonus` ({5,3,1}): extra points for the first, second and third team to submit at a spot
- `hint_cost` (2): subtracted per hint used on a spot, only if the team finds it (a spot never scores below zero)
- **Vote points** (10, 5, 2): for the most, second-most and third-most votes on each spot. Tied teams each get the full points for the place they share, and the next place is skipped (1st, 1st, 3rd). A photo with no votes earns nothing
- `hint_interval_min` (15): how often each team earns a hint token

Replacing a photo keeps the team's original submission time, so the speed bonus goes to whoever found it first. Since a team could submit a placeholder just to claim the time, the reveal is your referee: you can see every photo on the admin screen.

## How hints work

Teams earn one hint token every interval (15 minutes by default) and spend it on whichever spot they're stuck on. The first token spent on a spot unlocks its 200 m circle, the second its 50 m circle. Each hint shows a map with the shaded circle, a **Show where we are** button that adds the phone's location to that map, and a link to open the area in Google Maps for driving. Because the circles are offset independently, a team holding both can also use where they overlap.

The notes field on each hint is optional. It's a good place for a nudge the map can't give, like "Look for the mural on the side of the building."

## Good to know

- Security is deliberately light. There are no accounts: team codes act as passwords, hints stay hidden until unlocked, and other teams' photos stay hidden until voting opens. A determined tinkerer with browser developer tools could still upload junk or vote from several devices. That's fine for a team event, but don't put anything sensitive in it.
- Players can never see a spot's exact pin. Your original photos are re-saved on upload, which also strips their GPS data, so the public image files don't give away the location.
- Maps use OpenStreetMap, which needs no account or key.
- Photos are shrunk on the phone before upload (to about 1600 px), so uploads are quick on cellular. Supabase's free tier holds 1 GB of photos, far more than you'll need.
- When you're done, download any photos you want to keep from the `photos` bucket, then delete the Supabase project and the Netlify site.
