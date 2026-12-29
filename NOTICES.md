# Notices

Required Notice: Copyright Grover Richardson

Miru's own code is under the PolyForm Noncommercial License 1.0.0, in [LICENSE](LICENSE). The name Miru, the icon, the pictures and the sounds are not part of what you may use for something of your own. You may build the app with them for your own family.

## Plex
Miru works with Plex. It isn't made, checked or supported by Plex. Plex and Plex Media Server are trademarks of Plex and used under a license.

## What gets downloaded when you build it
These aren't in this folder. Xcode gets them from their makers, and each keeps its own license, whatever the license of Miru says.

**MPVKit 1.0.0**, the video player, from https://github.com/mpvkit/MPVKit. GNU Lesser General Public License, version 3. Used unchanged. It holds these free programs:

| Program | License |
|---|---|
| mpv | LGPL 2.1 or later |
| FFmpeg | LGPL |
| libass | ISC |
| libplacebo | LGPL 2.1 or later |
| libbluray | LGPL 2.1 or later |
| dav1d | BSD 2-Clause |
| uavs3d | BSD 3-Clause |
| libdovi | MIT |
| FreeType | FreeType License |
| FriBidi | LGPL 2.1 or later |
| HarfBuzz | MIT |
| libunibreak | zlib |
| uchardet | MPL 1.1 |
| Little CMS | MIT |
| OpenSSL | Apache 2.0 |
| shaderc | Apache 2.0 |
| GnuTLS | LGPL 2.1 or later |
| Nettle and Hogweed | LGPL 3 or later |
| GMP | LGPL 3 or later |

The texts of the LGPL and the GPL it refers to are in [Licenses](Licenses).

**To use your own copy of the player:** the makers' page explains how to build MPVKit from its source. Then, in `project.yml`, replace the two lines under `MPVKit:` with `path: ` and the folder of your copy, run `xcodegen`, and build. Nothing in Miru's license stops you from changing the player, or from taking it apart to find a mistake.

**Google Cast SDK 4.8.6**, for playing podcasts on Google speakers, from https://github.com/googlecast/google-cast-ios-sdk. Google's own terms. It isn't free software, and it can send Google details about the device and how casting is used. To build without it, take `GoogleCast` out of `project.yml` and the parts that use it out of `App/Listen/ListenPlayer.swift` and `App/Listen/ListenView.swift`.

## Services
- **Podcast Index** (https://podcastindex.org), with your own key and under their terms. Never put a key into the code.
- Ages and stars from **Common Sense Media** come through your own Plex server.

## Made for Miru
The chore animals, the timer's music and sounds, the made-up family, and the made-up films and shows for kids and grown-ups with their pictures were made for this app.
