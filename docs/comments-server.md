# Comments everybody can see

Without a server, comments stay on the iPhone they were written on. To let everybody with Mixdeck see, like and answer each
other's comments, the app needs one small database. [Supabase](https://supabase.com) has a free plan that is enough to start.

## Set it up (about 10 minutes, once)

1. Make a Supabase account and a **New project**. Pick a region near you. The app never needs the database password.
2. Open **SQL Editor**, paste everything from [comments-server.sql](comments-server.sql) and press **Run**. It should say "Success".
3. Open **Authentication > Sign In / Providers** and turn on **Anonymous sign-ins**. Nobody has to give an email. (The menu names change now and then.)
4. Open **Settings > API Keys** and copy the **publishable** key (or the older **anon** key). Copy the project's address from **Connect**. It looks like `https://abcdefgh.supabase.co`.
5. In `ios/project.yml`, fill in both values and build a new version:

   ```yaml
   COMMENTS_URL: "https://abcdefgh.supabase.co"
   COMMENTS_KEY: "sb_publishable_…"
   ```

These two are meant to be public: the rules in the database decide what the key may do. **Never** put the **secret** or
**service_role** key in the app, in this project or in a chat. It can read and delete everything.

To check it: open a song on two iPhones, comment on one, and the other shows it within 20 seconds while its Comments page is open.

## What it does

- The first comment, like or report makes an anonymous account. The server keeps the username, comments, likes, reports and the song each comment belongs to. Like any website, it also sees the IP address.
- People can only change their own things. Limits: 10 comments, 60 likes and 10 reports a minute.
- A comment reported by 3 people is hidden from everybody but its author.
- Blocking somebody happens on the iPhone only.
- Comments from before the server stay private. Each one has **Share with Everybody** in its menu.

## Looking after it

You are the one who runs the comments, so look at reports now and then. In the **SQL Editor**:

```sql
-- What was reported
select c.id, p.username, c.body, c.hidden, count(*) as reports
from public.reports r join public.comments c on c.id = r.comment join public.profiles p on p.id = c.author
group by c.id, p.username, c.body, c.hidden order by max(r.created_at) desc;

-- Delete a comment and its replies
delete from public.comments where id = 'the id';

-- Show a comment again that was hidden for no reason
delete from public.reports where comment = 'the id';
update public.comments set hidden = false where id = 'the id';

-- Remove somebody with everything they wrote
delete from auth.users where id = (select id from public.profiles where lower(username) = lower('the name'));
```

Good to know:

- Supabase pauses free projects that nobody uses for about a week. Comments then wait on the phones until you press **Restore** in its dashboard.
- Don't run Supabase's example that deletes old anonymous users. It would delete people's names and comments.
- Anybody can make several anonymous accounts, so the 3-report rule can be abused. Supabase allows 30 new accounts an hour from one address. You can lower that under **Authentication > Rate Limits**.
- The sign-in is kept in the iPhone's Keychain. On a new iPhone a person starts as somebody new, and their old username stays taken.
