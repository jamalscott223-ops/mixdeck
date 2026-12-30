# Mixdeck

An iPhone music player for YouTube, with playlist import and an optional Auto DJ. Built with SwiftUI for iOS 17 or later.

**Install it:** download the IPA from [Releases](https://github.com/jamalscott223-ops/mixdeck/releases) and follow [the Windows steps](docs/INSTALL.md).

## What it does

- Plays through YouTube's official embedded player.
- **Auto DJ** works on any song: play something, tap Auto DJ on the player, and it picks what comes next. Keep several mixes with their own settings (new songs or yours, energy, genre, how early to leave a song, skip intros). When it is off, only you change the queue.
- **Planned sets** are built from sections you control (length, energy, genre, familiar or new). You review the songs before anything plays.
- **Playlist import** from a pasted link or the share button, with a review screen to replace, retry or skip matches.
- Queue, playlists, smart playlists, synced lyrics, song radio, sleep timer, listening stats, backup, and a "Start Auto DJ" shortcut for Siri.

## Which links can be imported

| Link | Works? | Needs |
| --- | --- | --- |
| YouTube and YouTube Music playlists | Yes, any length | Nothing |
| Spotify playlists, albums and songs | Yes, any length | Nothing |
| Musi, SoundCloud and Deezer | Yes, any length | Nothing |
| Apple Music | Yes, the first 100 songs | Nothing |
| TIDAL | Yes. Tested up to 50 songs | Nothing |
| Demus and Amazon Music | No | Their links don't show the songs. Paste the list as text, or open a CSV file |

These read the public page behind the link. The pages aren't official interfaces, so an import can stop working when a service changes its site.

Songs from other services are matched to a YouTube video the first time they play, so one queue or Auto DJ set can mix every source.

## Limits

- Music is meant to keep playing when the phone locks or you leave the app. YouTube normally keeps that for Premium members, so it could stop working at any time.
- Auto DJ makes clean cuts, not crossfades or beat-matched mixes. YouTube gives apps no raw audio or volume control on iPhone.
- Searching needs no key. Mixdeck reads YouTube's public results page, which isn't an official interface, so it can stop working when YouTube changes its site. Adding your own free YouTube Data API key makes it use the official search instead (100 searches a day, then the page again).

Keys and sign-ins are stored in the iPhone's Keychain. None are in this repository.

## Build

GitHub Actions builds and tests every push on a Mac, and publishes a release for tags such as `v1.0.0`.
On a Mac: `brew install xcodegen`, run `xcodegen generate` in `ios/`, open `Mixdeck.xcodeproj` and press Run.

`public/` holds the earlier PC version: double-click `Mixdeck.vbs` (needs Node.js and Edge or Chrome). Its tests run with `node test.js`.
