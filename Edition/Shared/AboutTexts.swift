/// The words behind Privacy, Help and Credits. The same texts, as pages, are in docs/store.
enum AboutTexts {
    private static let podcasts = "If you put in your own key for it, searching for podcasts asks Podcast Index. Songs come from Apple Music."
    private static let more = """

    **Google speakers**
    Playing on them uses Google's Cast SDK, under Google's own terms. It can send Google details about the device and how casting is used.

    **Podcasts**
    Search by Podcast Index (podcastindex.org), with your own key.
    """

    static let privacy = """
    **The short version**
    \(Edition.name) has no ads, no tracking and no analytics. We don't collect anything about you or your kids. There is no \(Edition.name) account.

    **What stays on your devices**
    Your settings, your kids' birthdays, their lists and what they said to the microphone. Speech is turned into words on the device, and the recording isn't kept.

    **What goes to Plex**
    You sign in on Plex's own page. After that the app talks to Plex and to your own Plex server to show your profiles and library, to play videos and to remember where everybody stopped. Plex also gets the name and model of this device, like it does from any Plex app. If you change a kid's ratings, or allow or block a title, that's saved in your Plex account and on your server. Plex's own privacy policy covers what Plex does with it.

    **What goes through Apple**
    Settings sync through your own iCloud. If you connect several devices in the Kids' Hub, their lists travel through Apple's iCloud, locked with your family code. We can't read them. \(podcasts)

    **Podcasts**
    Pictures and episodes come straight from whoever makes the podcast, so their server sees a request from your internet address, like with any podcast app.

    **Kids**
    A grown-up sets up the app and stays in charge of it. We don't ask kids for personal information. A birthday is only used on your devices to decide what fits a kid's age.

    **Deleting everything**
    Signing out removes the sign-in from this device. Deleting the app removes the rest from it. Settings in iCloud can be removed in Settings, under your name, iCloud, Manage Storage. Lists sent through the Kids' Hub stay in Apple's iCloud after you disconnect, still locked, so nobody without your family code can read them. On plex.tv you can remove the app under Authorized Devices.

    **If this changes**
    We'll change this page and say so in the app before anything new is collected.
    """

    static let help = """
    **A title is missing on a kid's side**
    Kids see what fits their age. Movies and shows with no rating stay hidden until you allow them. Go to Exceptions, on the first page of Parent Settings, and add the title.

    **Everything is missing on a kid's side**
    Check the birthday under Profiles. Then look at Learning time. When it's on, only titles in a Plex collection with Educational in its name show until it ends.

    **"Couldn't reach your Plex server"**
    Check that the computer with Plex on it is on, and that this device may use your local network (Settings, Privacy & Security, Local Network). Away from home, Plex needs remote access, and Plex may ask for a paid plan for that.

    **A new kid**
    Add a managed user on plex.tv, under Plex Home. The new face shows up here by itself. Then set the birthday under Profiles.

    **I forgot my passcode**
    On the passcode page, tap the math question. Then pick a new passcode from your own profile's menu.

    **The microphone doesn't work**
    Allow the microphone and speech recognition in Settings, Apps, \(Edition.name).
    """

    static let credits = """
    **Plex**
    \(Edition.name) works with Plex. It isn't made, checked or supported by Plex. Plex and Plex Media Server are trademarks of Plex and used under a license.

    **Age ratings**
    Ages and stars from Common Sense Media come through your Plex server.

    **Music**
    The timer's music and sounds were made for this app.
    \(more)

    **The video player**
    Playing videos uses MPVKit (github.com/mpvkit/MPVKit), version 1.0.0, under the GNU Lesser General Public License, version 3. It holds these free programs, each under its own license:

    mpv, LGPL 2.1 or later
    FFmpeg, LGPL
    libass, ISC
    libplacebo, LGPL 2.1 or later
    libbluray, LGPL 2.1 or later
    dav1d, BSD 2-Clause
    uavs3d, BSD 3-Clause
    libdovi, MIT
    FreeType, FreeType License
    FriBidi, LGPL 2.1 or later
    HarfBuzz, MIT
    libunibreak, zlib
    uchardet, MPL 1.1
    Little CMS, MIT
    OpenSSL, Apache 2.0
    shaderc, Apache 2.0
    GnuTLS, LGPL 2.1 or later
    Nettle and Hogweed, LGPL 3 or later
    GMP, LGPL 3 or later

    They are used unchanged. Their source code is at the address above, and the license texts come with it.
    """
}
