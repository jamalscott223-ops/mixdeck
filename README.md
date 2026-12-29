# Mixdeck

An iPhone music player for YouTube, with playlist import and an optional Auto DJ. Built with SwiftUI for iOS 17 or later.

**Install it:** download the IPA from [Releases](https://github.com/jamalscott223-ops/mixdeck/releases) and follow [the Windows steps](docs/INSTALL.md).

## What it does

- Plays through YouTube's official embedded player.
- **Auto DJ** plans a set from sections you control (length, energy, genre, familiar or new). You review the songs before anything plays. When it is off, only you change the queue.
- **Playlist import** from a pasted link or the share button, with a review screen to replace, retry or skip matches.
- Queue, playlists, smart playlists, synced lyrics, song radio, sleep timer, listening stats, backup, and a "Start Auto DJ" shortcut for Siri.

## Which links can be imported

| Link | Works? | Needs |
| --- | --- | --- |
| YouTube and YouTube Music playlists | Yes, up to 200 songs without a key | Nothing. A free YouTube key lifts the 200 limit |
| Spotify playlists | Yes, through Spotify's API | A Spotify Premium account's own Client ID |
| Spotify's own editorial playlists | No | Spotify blocks them for other apps |
| Musi, Demus, Apple Music, SoundCloud, Deezer, TIDAL, Amazon Music | No | They don't let an app like this read a playlist from its link. Paste the song list as text instead |

## Limits

- Music stops when the phone locks or you leave the app. YouTube requires its video to stay on screen.
- Auto DJ makes clean cuts, not crossfades or beat-matched mixes. YouTube gives apps no raw audio or volume control on iPhone.
- Searching needs no key. Mixdeck reads YouTube's public results page, which isn't an official interface, so it can stop working when YouTube changes its site. Adding your own free YouTube Data API key makes it use the official search instead (100 searches a day, then the page again).
- Song radio with new songs needs your own free ListenBrainz token. Without it, radio uses your library.

Keys and sign-ins are stored in the iPhone's Keychain. None are in this repository.

## Build

GitHub Actions builds and tests every push on a Mac, and publishes a release for tags such as `v1.0.0`.
On a Mac: `brew install xcodegen`, run `xcodegen generate` in `ios/`, open `Mixdeck.xcodeproj` and press Run.

`public/` holds the earlier PC version: double-click `Mixdeck.vbs` (needs Node.js and Edge or Chrome). Its tests run with `node test.js`.
