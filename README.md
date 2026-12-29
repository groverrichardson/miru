# Miru

A player for your own Plex server, with a side for the kids and a side for you. For iPhone, iPad and Apple TV.

**This is public code, free for families.** You can read it, build it for your own family and change it. You can't sell it or use it in a business. See [What you can't do with it](#what-you-cant-do-with-it).

It's one app with two sides, one for you and one for your kids.

![The grown-ups' home screen on an iPhone](pictures/iphone-grownups-home.png)

![The grown-ups' home screen on Apple TV](pictures/tv-grownups-home.png)

![A kid's home screen on an iPad, with made-up movies](pictures/ipad-kids-home.png)

![A kid's home screen on Apple TV](pictures/tv-kids-home.png)

![The page for your own server and keys](pictures/your-server-and-keys.png)

Every movie, picture and person in the pictures on this page is made up.

## What it does

**For the kids**
- Big pictures instead of words, and a microphone to ask for a show out loud.
- Only what fits their age, and what you allow or block.
- Screen breaks, learning time, a daily limit and a lock on school mornings. All of it is off until you turn it on.
- Lists with pictures, chores with timers, a surprise animal at the end, and an allowance to keep count of.
- Podcasts and Apple Music.

**For the grown-ups**
- Your whole library, with search, watchlist and collections.
- A player for most kinds of files, with subtitles that can line themselves up.
- Live TV, downloads, and your phone as a remote for the TV.
- Wishes from the kids, to say yes or no to.

## What you need

| You need | Why |
|---|---|
| A **Plex Media Server** with your own movies and shows, and a Plex account | Miru has nothing of its own to watch |
| A **Plex Home** with a managed user for each kid | That's how Miru knows who's watching |
| An iPhone or iPad with iOS 26, or an Apple TV with tvOS 26 | |
| A **Mac with Xcode 26** or newer, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) | To build it. It isn't in the App Store |
| An **Apple Account** | A free one works, but the app stops after 7 days and you build it again. A paid developer account ($99 a year) keeps it running for a year |

Some parts need something more:

| Part | What it needs | Without it |
|---|---|---|
| Podcast search | Your own free key from [Podcast Index](https://api.podcastindex.org/signup) | You add podcasts by their address |
| Live TV | Live TV set up on one of your Plex servers, with channels made from titles in your library | The tab stays empty |
| Downloads | Plex Pass | Everything plays from the server |
| Watching away from home | Plex may ask for a paid plan | It works at home |
| Apple Music | A subscription, and MusicKit switched on for your app at Apple, which needs a paid developer account | The Music side stays empty |
| The same settings on every device | iCloud, which needs a paid developer account | Settings stay on each device, and the Kids' Hub works on the home Wi-Fi |
| Recorded voices | Your own ElevenLabs key and a voice you may use | Your device's own voice reads the lines |

In the app, **Parents, Your server and keys** shows what's connected, what each thing is for and what works without it.

## Build it

1. Install XcodeGen. With [Homebrew](https://brew.sh) that's `brew install xcodegen`.
2. Copy `Local.example.xcconfig` to a new file named `Local.xcconfig`, and put in your Apple team ID and a bundle ID of your own, like `com.yourname.miru`. It's the only file you have to fill in, and git ignores it, so your team ID stays with you.
3. In this folder, run `xcodegen`. It makes `Miru.xcodeproj`.
4. Open `Miru.xcodeproj` in Xcode. The first time, it downloads the video player and Google's speaker kit, which are large.
5. Pick **Miru** for iPhone and iPad or **MiruTV** for Apple TV, pick your device, and press Run.

**Just looking?** Pick a simulator. You need no team ID and no `Local.xcconfig` for that. Then tap **Look around first** in the app for a made-up family with made-up movies.

Run `xcodegen` again after changing `project.yml` or after adding a file.

### Turning on iCloud
1. Set `MIRU_ICLOUD = YES` in `Local.xcconfig`.
2. In Xcode, open Signing & Capabilities. Xcode makes the container `iCloud.` plus your bundle ID.
3. For the Kids' Hub between devices with different Apple Accounts, open the [CloudKit Console](https://icloud.developer.apple.com), pick your container and import `tools/hub-schema.ckdb`.

What the family sends through it is locked with your family code before it leaves the device.

### Recording your own voices
`ELEVENLABS_API_KEY=... python3 tools/make_voice_lines.py <voice id>` records the lines in `App/Resources/VoiceLines/lines.json`. Only use a voice you have the right to use, and don't share the files unless your plan allows it.

## First start
1. Connect Plex. You sign in on Plex's own page, and Miru never sees your password.
2. Pick a passcode for grown-ups.
3. Say who the kids are, and add their birthdays. A kid without one sees nothing yet, because Miru can't tell what fits.

## What you can't do with it
- **Sell it, or use it in a business.** The license is [PolyForm Noncommercial 1.0.0](LICENSE).
- **Pass it on as your own.** The name Miru, the icon, the pictures and the sounds aren't yours to use for another app. If you share a copy, the license and the line in it that starts with "Required Notice" go along.
- **Put it in the App Store.**
- **Go around Plex's rules.** Downloads check for Plex Pass, and that check stays.
- **Expect it to find movies for you.** It plays what's on your own server.

Other people's code that Miru uses keeps its own license. [NOTICES.md](NOTICES.md) lists it, and says how to build Miru with your own copy of the video player.

## What isn't in here
The version our own family uses has a few parts that only make sense at our house, like our movie night. Those are left out, along with everything about us.

## What happens to your family's information
Miru has no ads, no tracking and no server of its own. Settings and birthdays stay on your devices, and in your own iCloud if you turn that on. Speech is turned into words on the device. When you sign in, Plex gets the name and model of your device, like it does from any Plex app. Never put a key or a password into the code, and look through your changes before you share them.

## Where things are
| Folder | What's in it |
|---|---|
| `App` | iPhone and iPad |
| `AppTV` | Apple TV |
| `Shared` | What both use, like Plex, the player, the age rules and the Kids' Hub |
| `Edition` | Names, starting lists, the first start, the made-up family |
| `Tests` | A few checks. Press Command U in Xcode |
| `tools` | Recording voices, and the iCloud layout |

---

Miru works with Plex. It isn't made, checked or supported by Plex.
