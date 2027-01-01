# Mixdeck

An iPhone music player for YouTube, with playlist import and an optional Auto DJ. Built with SwiftUI for iOS 17 or later.

**Install it:** download the IPA from [Releases](https://github.com/jamalscott223-ops/mixdeck/releases) and follow [the Windows steps](docs/INSTALL.md).

## What it does

- Plays through YouTube's official embedded player.
- **Auto DJ** works on any song: play something, tap Auto DJ on the player, and it picks what comes next. Keep several mixes with their own settings (new songs or yours, energy, genre, how early to leave a song, skip intros). When it is off, only you change the queue. It learns from the songs you finish, skip and like, and that stays on your iPhone.
- **Planned sets** are built from sections you control (length, energy, genre, familiar or new). You review the songs before anything plays.
- **Playlist import** from a pasted link or the share button, with a review screen to replace, retry or skip matches.
- **Discovery:** say what you feel like hearing, daily mixes, new songs and new albums by your artists, song radio, artist pages.
- **Control:** never pick an artist, snooze a song, private listening, and a page that shows what Auto DJ learned.
- Queue with undo, playlists with folders, pins, notes and covers, smart playlists, synced lyrics with translation, playback speed, sleep timer, stats with a shareable recap, backup, Siri actions and app icon shortcuts.

## Which links can be imported

| Link | Works? | Needs |
| --- | --- | --- |
| YouTube and YouTube Music playlists | Yes, any length | Nothing |
| Spotify playlists, albums and songs | Yes, any length | Nothing |
| Musi, SoundCloud and Deezer | Yes, any length | Nothing |
| Apple Music | Yes, any length (tested with 2,097 songs) | Nothing |
| TIDAL | Yes. Tested up to 50 songs | Nothing |
| Demus and Amazon Music | No | Their links don't show the songs. Paste the list as text, or open a CSV file |

These read the public page behind the link. The pages aren't official interfaces, so an import can stop working when a service changes its site.

Songs from other services are matched to a YouTube video the first time they play, so one queue or Auto DJ set can mix every source.

## Limits

- Music is meant to keep playing when the phone locks or you leave the app. YouTube normally keeps that for Premium members, so it could stop working at any time.
- The equalizer and crossfade need YouTube's plain video file, so songs play in standard quality while either is on. A song without one plays as usual. The same goes for Auto DJ and saved mixes. Beats are matched only when the two songs are close enough in speed and the beat is clear.
- Mixdeck reads YouTube's public results page to search. It isn't an official interface, so searching can stop working when YouTube changes its site.

## Signing in

You never have to paste an API key. For private playlists you can sign in to Spotify or Apple Music under Import Playlist. That opens the service's own website inside the app, so Mixdeck never sees your password, and iOS keeps the sign-in as Safari would. Then open a playlist there and tap Import This Playlist.

YouTube uses Google's official sign-in sheet, which gives Mixdeck read-only access to your playlists and liked videos. It needs a client ID, which names the app to Google and isn't a secret. Create one for iOS in Google's [Personal mode](https://support.google.com/cloud/answer/15549945), turn on the YouTube Data API v3 in the same project, and put the ID in `GOOGLE_CLIENT_ID` in `ios/project.yml`. Only the Google account that created it can sign in. Without an ID the YouTube sign-in is hidden, and public and unlisted links still work.

## Build

GitHub Actions builds and tests every push on a Mac, and publishes a release for tags such as `v1.0.0`.
On a Mac: `brew install xcodegen`, run `xcodegen generate` in `ios/`, open `Mixdeck.xcodeproj` and press Run.

`public/` holds the earlier PC version: double-click `Mixdeck.vbs` (needs Node.js and Edge or Chrome). Its tests run with `node test.js`.
