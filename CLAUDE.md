# LogoLight: notes for picking up work

A macOS menu bar app that controls the illuminated Apple logo on the back of the MacBook Pro
with PROLED XDR Display: on/off, fades, effects. Start with `README.md` (features, how it
works, project layout). Then read `docs/corebrightnessd.md`, which has everything known about
the private interface the app uses, and `tools/probes/README.md` for the tools that found it.

## Build and test

```sh
make test      # swift run LogoLightTests (a plain executable, see below)
make app       # build/LogoLight.app, ad-hoc signed, hardened runtime
make install   # copy to /Applications, (re)launch
```

- **The app builds with the Command Line Tools alone.** XCTest and swift-testing aren't available
  there, so the tests are an executable target with a tiny harness
  (`Sources/LogoLightTests/Harness.swift`). Add new suites to `Sources/LogoLightTests/main.swift`.
  The harness ends the run, naming the test, when one takes over 60 s (they wait on a fake clock by
  yielding, so a wait for something that never happens would spin forever), and output is
  line-buffered, so a log is complete up to where a run stopped. Warnings in the tests only show in
  a build that recompiles them (`touch Sources/LogoLightTests/*.swift` first).
  Only the Control Center control (`Controls/`) needs Xcode 26+ (this MacBook has Xcode 27.3, seen
  2026-12-20; it had 27.2 when it built 1.4.0):
  `build-app.sh` builds it with `swiftc` and Xcode's `appintentsmetadataprocessor`, the way Xcode
  builds a widget extension, and leaves it out when that tool or the macOS 26 SDK is missing.
- Swift 6 language mode with strict concurrency. Everything UI- and hardware-facing is
  `@MainActor`, and Timer and notification closures use `MainActor.assumeIsolated`.
- The app bundle is assembled by `scripts/build-app.sh` (there's no Xcode project).
  `Resources/Info.plist` is a template with `LSUIElement` (no Dock icon).
- The Control Center control (a toggle, shown as "LogoLight" since 1.3.0; its kind is still
  `Backlight`, which mustn't change, or placed controls are orphaned) is an extension. It's sandboxed (the system
  ignores extensions that aren't), and reaches the running app through `ControlLink` (a Mach port
  named `<bundle ID>.control`, the one name its entitlements let it look up); only the app touches
  the logo. `ControlLink.swift` is compiled into both, so it mustn't use the rest of LogoLightCore.
  WidgetKit gives apps no slider, only toggles and buttons. The user asked for a brightness slider
  there; Brighter/Dimmer buttons and a button opening the menu's slider were tried, and the user
  had them removed ("these buttons doesn't make much sense"). A debug build run from `.build` has no
  bundle ID and serves no port.

## Which Mac

Only the **MacBook Pro with PROLED XDR Display** has the logo. On any other Mac (e.g. the
Mac mini) everything builds, the tests pass (the one live-hardware test skips), and the app
runs but says the logo isn't available. (The Mac mini's Xcode is 26.6, whose swiftc doesn't know
`-const-gather-protocols-list`; since 2026-11-22 `build-app.sh` then passes the frontend's
`-const-gather-protocols-file`, so `make app` builds there too, and the control's App Intents
metadata came out the same as in the 1.4.0 release but for the tool's version.) When the user
turns on Remote Control in a Claude Code session on the MacBook (`/remote-control`, in this session
too), `ListAgents` here lists it, and it runs livecheck and probes sent with `SendMessage` and sends
the output back (first done 2026-11-20). The MacBook also answers `ssh mbp-lee` from the Mac mini
while it's awake (the user's SSH config; first used 2026-12-20): enough to install a build and read
`log show`, `pmset` and `ioreg`, but an SSH session can't use the MacBook's keychain.

So:

- Logic changes can be made and tested anywhere. The fakes in
  `Sources/LogoLightTests/ControllerTests.swift` (`SimulatedMac`, `FakeDaemon`, which logs every
  key it's sent, and `FakeClock`) model the real hardware's behaviour. Use
  `Fixture(timeDriven: true)` for new tests: the fake's fades then move as the code sleeps, along
  the measured curve in the daemon's 17.5 ms frames, so landings and overshoots look like the
  real logo's. Its timing is exact, though, and the real one isn't: a 10 ms sleep runs about 2 ms
  late, and frames come 12–19 ms apart. So timing-sensitive tests also run under the `Timing`
  variations in `FadeTests.swift` (polls up to 15 ms late, frames 12–19 ms apart); a landing that
  counted its sleeps instead of reading the clock passed with exact timing and bounced with late
  polls. The test binary takes about 5 s (11 s until 2026-11-22, when `settle()` in `FadeTests.swift`
  stopped waiting 500 turns every time). `LightEmitter` takes the clock (the fake's `daemon.time` in tests). The fake can trace
  the level every millisecond, and `FakeClock.returnsWhenCancelledLate`
  makes a sleep that's cancelled once its time is up return normally, as `Task.sleep` does. (The older
  tests move a fade a step per read instead.)
- Anything that changes what the LED does must be checked on the MacBook before it's called
  done, with `tools/livecheck`. Say so explicitly if it wasn't.
  livecheck ends with a count ("N checks, M failed", the failed ones listed) and a status: 0 when
  every check passed, 1 when any failed, 2 when it didn't start, 130 when interrupted. Before it
  writes anything, every mode but `--hear` checks that the Mac has the logo, that the logo is on,
  that LogoLight isn't running and that Codeman isn't blinking the logo (a blink during the run
  fails it), and Ctrl-C or a kill puts normal lighting back in every mode (2026-11-22). **That
  version hasn't been run on the MacBook yet**: on the Mac mini it builds and stops at "This Mac has
  no illuminated logo". The effect samples and Breathe's cycles now have verdicts too, with
  tolerances taken from earlier runs (a peak within 0.06 of its level, a cycle within 0.2 s of
  6.3 s): if one says OFF where the numbers look as they always did, widen it.
- To see the panel anywhere, without touching the logo or the screen, draw it to PNGs in each
  state from a debug build: `LOGOLIGHT_RENDER_PANEL=/some/folder .build/debug/LogoLight`. It
  prints any label that doesn't fit, so check its output after changing the layout. With
  `LOGOLIGHT_RENDER_MENU=1` it also draws the whole menu (`menu-dark.png`, `menu-light.png`): the panel
  with the menu's own items under it, imitated (an `NSMenu` can't be drawn offscreen), in the menu's
  rounded shape on clear. That's what the README's menu GIF is made from.
  The switches are `LogoSwitch`, drawn by the app: AppKit's `NSSwitch` draws grey inside a menu until
  the menu's window becomes key, a moment after it opens, which looked slow. What the panel shows
  and greys out is worked out in `PanelState` (LogoLightCore), which has tests.
  `LOGOLIGHT_OPEN_MENU=1 .build/debug/LogoLight` opens the real menu. Quit LogoLight first, and
  don't use it while the user is working: it interrupts them, and the menu won't stay open.

**A release can be built and signed on the Mac mini, but is notarized through the MacBook** (1.4.1
was made this way, 2026-12-20):
- Build with `DEVELOPER_DIR=/Library/Developer/CommandLineTools SIGN_IDENTITY="Developer ID
  Application: …" scripts/build-app.sh`. The Mac mini's Command Line Tools are 27.2's (Swift 6.4.2
  and the macOS 27.2 SDK, what the MacBook built 1.4.0 with), where its Xcode 26.6 has Swift 6.3
  and the 26.5 SDK. `build-app.sh` then takes actool, appintentsmetadataprocessor and xcodebuild's
  version from Xcode 26.6, and it refuses a Developer ID build with an SDK older than the macOS
  it's made on. 1.4.0's source built this way matched the release: the control's binary byte for
  byte, the app's functions in name, order and size (the toolchain's rpath differs), and the App
  Intents metadata and the icon catalog but for the tools' versions.
- The Developer ID identity is in the Mac mini's System keychain, which a Codeman session can use.
  It's another certificate than the MacBook's, of the same team, so the app's designated
  requirement is the same as 1.4.0's (checked). The login keychain can't be used there ("User
  interaction is not allowed"), so a notarytool profile can be neither read nor stored.
- The `logolight` notarytool profile is in the MacBook's login keychain, which an SSH session can't
  use either (`keychainLocked`). So: zip the signed app (`ditto -c -k --keepParent
  build/LogoLight.app dist/LogoLight-X-upload.zip`), copy it to the MacBook, and have the user run
  `xcrun notarytool submit LogoLight-X-upload.zip --keychain-profile logolight --wait` in the
  MacBook's Terminal (or its Claude Code session). Once it says Accepted, staple on the Mac mini
  (`xcrun stapler staple build/LogoLight.app`, which needs no login), check with `spctl --assess
  --type execute --verbose=2` ("Notarized Developer ID") and zip with `ditto -c -k --keepParent`
  into `dist/LogoLight-X.zip`, as `scripts/notarize.sh` does after its own submit.
- The notary login itself (the Apple ID and an app-specific password) isn't on the Mac mini. An
  app-specific password kept there for another project was tried with the user's leave and
  refused, since the Apple ID isn't there; asked for the Apple ID, the user pointed to the MacBook
  instead ("the macbook is running now").

## Rules learned the hard way

- **Never let a failed build reach the hardware.** Chain build-and-run with `&&`, not `;`, and
  don't pipe the build (`swift build | tail && run` tests `tail`, not the build). Send its output
  to a file instead. This has gone wrong twice: a stale binary ran against the real logo.
- Writing to `corebrightnessd` changes the real logo immediately, for every user. Quit LogoLight
  before experimenting (its effects fight you), and restore normal lighting afterwards (the
  command is in `tools/probes/README.md`).
- Writing `DisplayLogicalState` with the value it already has is ignored. Release a held level
  with a state *change*.
- `DisplayLogicalState` moves the keyboard backlight as well as the logo, and reading it back gives
  the last value sent to anything. So `LightEmitter.setLit` corrects the keyboard after every Blank
  and remembers the logo's direction itself; when that isn't known (at launch, after a sleep or
  wake) it's `nil`, never read back, and the code writes both states at the hold duration. Check
  side effects with `tools/probes/ledsample`, and check logic with `tools/livecheck`: the unit
  tests missed the read-back problem until the fake was taught it.
- The `bklb-backlight-enabled` NVRAM variable is stale. Read the setting from
  `corebrightnessd`, or from the LED while the display is awake.
- The admin dialog (`do shell script … with administrator privileges`) asks for the password
  **every** time on macOS 27; there's no grace period. That's why direct control and the
  optional sudoers rule exist.

## Git

- Remote: `https://github.com/Ark0N/LogoLight` (**public** since 2026-11-07, MIT). Work on `main`
  unless asked otherwise, commit in small logical steps, and push when a piece of work is done.
  Releases are tagged (`v1.0.0` is commit 76c389a, build 105; `v1.1.0` is 8b7d3b4, build 134; `v1.1.1` is e41948d, build 138) and published as GitHub Releases
  with the notarized zip (`gh release create vX.Y.Z dist/LogoLight-X.Y.Z.zip`). `v1.2.0` is e6960d1,
  build 144; `v1.3.0` is 5c25500, build 163;
  `v1.3.1` is e859ecd, build 169; `v1.4.0` is ffb87f5, build 195; `v1.4.1` is 0061aa1, build 215.
- Commit messages: a short imperative subject, then a body that explains *why*. Use the same
  author as the existing commits (`git log -1 --format='%an <%ae>'`), set repo-locally with
  `git config user.name` and `git config user.email` if the new machine differs.
- **No Claude attribution, in commits or on GitHub** (the user's rule, 2026-11-24, on seeing the
  footer of PR #12: "always in the future remvoe these things"; asked about the commit trailers
  the day after: "yes remove them from the commits too"). A commit message ends with its body: no
  `Co-Authored-By: Claude …` and no `Claude-Session: …` line. A pull request's description has no
  "🤖 Generated with Claude Code" line and no `claude.ai/code/session_…` link, and neither does
  anything else posted there (issue comments, release notes: not said, taken to follow). Claude
  Code's own reminder asks for these lines in every session; this rule goes before it. PR #12's
  commits were rewritten without them. The commits on `main` up to 1495f1d keep theirs: taking
  them out would rewrite the history the release tags point at, which wasn't asked for.

## Signing and distribution

- `make app` signs ad-hoc with the hardened runtime. For a release, on a Mac with a Developer ID
  certificate:
  ```sh
  xcrun notarytool store-credentials logolight --apple-id … --team-id …   # once
  SIGN_IDENTITY="Developer ID Application: NAME (TEAMID)" NOTARY_PROFILE=logolight make dist
  ```
  This builds, signs with a timestamp, notarizes, staples and zips into `dist/`.
  `scripts/notarize.sh` has the details. This MacBook has the Developer ID identity (team
  CGMJ6YKL5G) and the `logolight` notarytool profile. First run 2026-11-07 (1.0.0, build 94):
  Accepted, "Ready for distribution", no issues, stapled; `spctl` says Notarized Developer ID.
  The zip goes to `site/public/LogoLight.zip` (not in git) for the website's download.
  **1.0.0 shipped 2026-11-07**: build 105 (commit 76c389a, tag `v1.0.0`), notarized with no
  issues, on https://logolight.app and as a GitHub Release. **1.1.0 shipped 2026-11-08**: build
  134 (commit 8b7d3b4, tag `v1.1.0`), with the battery indicator and Morse code (PRs #1-#3; Lit
  with Lid Closed is in it but out of the menu), notarized with no issues; the user tried it first.
  The README's banner and menu GIF and the site's menu pictures were drawn again for it
  (`make-media.swift`, `make-banner.swift`, and the site's from `LOGOLIGHT_RENDER_PANEL` at scale 5,
  transparent: no effect for on and off, Breathe at 0.9 with the glow at 0 for the hero). The site's
  `og.jpg` then still showed the 1.0 menu (since 1.2.0 it's the banner, as `og-120.jpg`). **1.1.1 shipped the same
  day**: build 138 (commit e41948d, tag `v1.1.1`), Lit with Lid Closed back in the menu with
  "External display only" under it, notarized with no issues; the hero's HTML menu has the item.
  **1.2.0 shipped 2026-11-09**: build 144 (commit e6960d1, tag `v1.2.0`), the Sound effect (PR #4),
  notarized with no issues, on the site (a Sound feature tile, no change to the hero's demo, which
  is CSS animation) and as a GitHub Release. The user tried the branch build first and asked for a
  snappier rise and fall, which went in before the release. The README's banner and menu GIFs
  and the site's menu pictures were drawn again with the Sound row (the panel is now 450 points
  tall, so the site's menu pictures are 850 × 2250 and `.screen` is 626 points); the taglines say
  "or glow with your music". The user then asked for the README's menu GIF to "show the whole app
  including the disable password and other options" and to be bigger: since then it's the whole
  menu (`LOGOLIGHT_RENDER_MENU`, 582 points tall with Disable Password and Launch at Login
  checked) at scale 4, 680 × 2328, shown 320 wide, with clear corners edged onto GitHub's page
  colours (`page` in `make-media.swift`). The site's pictures are cached for a day under their names (`_headers`),
  so redrawn ones get a new name: `menu-*-120.png` and `og-120.jpg` (the banner at 1200 × 630,
  `sips -z 630 1200 docs/banner.jpg`). The user saw the old pictures until that was done.
  On a phone the hero's scene was taller than the screen (626 points at 1.25 px each), so Safari's
  floating toolbar covered the menu's last items, and the menu sat right of centre (2026-11-10, the
  user: "on the website this is fucked up"). In one column (≤ 959 px) the scene is now only the corner
  around the menu, 237 × 650 points, with `--pt` taken from the small viewport's height (`100svh`,
  less 155 px for the header and the toolbar), so it's seen whole; the pause button sits under the
  menu. Checked in Chromium at phone sizes, not yet on the user's iPhone. The scene's heights and
  the place of the light over the hero's lid come from `--panel-height` (450) in `style.css`: a
  taller panel (the Charging row's 487 points) needs that one number changed, and the 155 px
  checked. The light was still placed for the 413-point panel after the Sound row made it 450, so
  it sat 3.7 points below the logo (the user: "the lighted mac logo moves down"). **Fetch before
  deploying**: a deploy from a checkout behind `origin/main` put an older `style.css` live for a
  few minutes (2026-11-10). `make deploy` now refuses that.
  **1.3.0 shipped 2026-11-10**: build 163 (commit 5c25500, tag `v1.3.0`), asked for as "rename the
  Backlight text with LogoLight and merge all the PRs and make a new release, update ALL the
  graphics for it". It has the Charging light (PR #5), stepping aside for Codeman (PR #6), external
  displays kept told the lid is closed (PR #7, from p3solutions-co, read before merging), and the
  switch at the top called LogoLight, in the menu and in Control Center (the README and site say
  "the LogoLight switch"). Notarized with no issues, on the site and as a GitHub Release. The
  notarized app was only launched for a few seconds and quit; the user didn't try this build first.
  Every picture was drawn again: the banner, the menu GIFs (the whole menu is 619 points tall,
  680 × 2476), the lid clips, the site's menu pictures (850 × 2435, `menu-*-130.png`) and
  `og-130.jpg`. `control-center.png` (`control-center-130.png` on the site) is the user's
  screenshot with arrows and has no script: the word Backlight was replaced in its heading and its
  fourth step, in the system font sized to match (bold 59.9 px, regular 32.1 px, on #0e1014). The
  site has a Charging feature (`tile-yellow`, `#i-bolt`).
  On the MacBook before the release (Codeman closed): `tools/livecheck --charging` twice and the
  full run, all ok but one line. Breathe while "charging" peaked at the brightness (0.265 at 0.5)
  with cycles of 6.31 and 6.29 s, and switching Charging off landed in 1.0 s with no bounce.
  **Codeman's blinker (`codeman-desktop --logo-blink`) drives the logo while LogoLight is quit**: a
  first run with it going read a peak of 1.0 and cycles of 7.5 and 3.8 s. Check for it before
  livecheck. The one line: `sound: beats at 2 Hz` counted 8, 1 and 6 of 10 beats; 1.2.0's code
  counted 7 twice the same evening, so it isn't from this release, and wasn't looked into.
  **1.4.0 shipped 2026-11-20**: build 195 (commit ffb87f5, the merge of PR #10, tag `v1.4.0`), the
  logo's brightness untied from the display's (issue #9), notarized with no issues ("Ready for
  distribution"), on the site and as a GitHub Release. The user tried the ad-hoc build 194 of the
  branch first: "I tested it, seems to work as it should". It was built, notarized and deployed by
  the MacBook's Claude Code session over Remote Control; the zip was then downloaded from the site,
  its sha256 checked against the MacBook's, and released from the Mac mini. Right after a deploy,
  the edge served the old `LogoLight.zip` and `llms.txt` for about a minute.
  Not checked for 1.3.0: PR #7 with the lid closed (its author measured it), the loan with a real
  Codeman, the plug-in wait with a real charger, and the Charging row and the new name in the real
  menu and in Control Center.
- The website deploys with `make deploy` (`scripts/deploy-site.sh`, since 2026-11-22), which runs
  `npx wrangler deploy` in `site/` only once its checks pass: it fetches and refuses a checkout
  behind `origin/main`, a missing `site/public/LogoLight.zip` (it isn't in git, so a Mac that didn't
  make the release has none, and the download would be a 404), a zip that isn't the version the
  page's JSON-LD names, and one that isn't notarized. `make deploy CHECK=1` only checks. The Mac
  mini has 1.4.1's zip there (the one it made). Wrangler was logged
  in with the user's Cloudflare account on the MacBook and, since 2026-11-11, on the Mac mini, where
  the login had expired by 2026-12-20 ("could not be refreshed"; the MacBook's wasn't tried, since
  it has no Node but Codeman's own) and was renewed that day with a device login; the Worker
  "logolight" serves logolight.app and www. The user's browser may be on another device, where
  the usual `wrangler login` can't reach its localhost callback and times out after 2 minutes:
  run `npx wrangler login --device` in the background and give the user the link and code it
  prints (5 minutes to approve). For a new
  version: bump `VERSION`, `make dist`, copy the zip to `site/public/LogoLight.zip`, update the
  version and date in the site's JSON-LD (`index.html`) and `llms.txt` and the sitemap's
  `lastmod`, deploy, tag, `gh release create`, then ping IndexNow (below), and run
  `gh workflow run logolight.yml -R Ark0N/homebrew-tap` (or the tap catches up within a day).
  The release notes follow 1.3.1's: they open with "Install it with [Homebrew](https://brew.sh),
  or download `LogoLight-X.Y.Z.zip` below:" and the command in a `sh` block (the user asked for
  it at the top, 2026-11-12), then what changed, then the download paragraph; from the next
  release on, also `brew upgrade --cask logolight` for those who installed it that way.
- **Homebrew** (2026-11-11, the user's choice): `brew install --cask ark0n/tap/logolight`, from
  the public tap `Ark0N/homebrew-tap` (`Casks/logolight.rb`). Its workflow looks for a newer
  LogoLight release daily, points the cask at it, and pushes that only after `brew style`, `brew
  audit` and a real install and `--zap` uninstall pass on a macOS runner; pushes and PRs get the
  same checks. Homebrew 6+ loads a non-official tap only once it's trusted: installing by the full
  name trusts that cask, so the README's line works as it is (the user installed 1.3.1 that way,
  2026-11-12: "brew install works"). The official homebrew-cask needs a
  more notable repo (far more stars when self-submitted); worth trying once LogoLight has them.
  The cask's `zap` removes the sudoers rule (it's not in `uninstall`, whose `delete` runs `sudo`
  even when there's nothing to delete).
- **Promotion on GitHub** (2026-11-11): the repo has 20 topics (GitHub's limit). LogoLight is in
  jaywcjlove/awesome-mac (Menu Bar Tools, PR #4349); serhii-londar/open-source-mac-os-apps PR
  #2026 waits for that list's batch merges. iCHAIT/awesome-macOS takes PRs only from
  collaborators since 2026-10-21 and closed outside suggestions as not planned, so don't retry it.
  gendotnew/macos-apps (100 open PRs, rare merges) and guyzyl/awesome-macos-apps (the owner
  curates it) aren't worth a PR. The repo has no custom social preview yet (Settings, Social
  preview: `docs/banner.jpg` fits, 2400 × 1260 and 300 KB); GitHub has no API for it.
- SEO and AI search: `robots.txt` welcomes every crawler and lists `sitemap.xml`; `llms.txt` is a
  plain-text summary for AI assistants; `index.html` has JSON-LD (the app, and the FAQ, which must
  match the page's). ChatGPT's search leans on Bing's index, so after a deploy that changes the
  page, tell Bing and the other IndexNow engines (the key file is
  `site/public/5ac2b92d275422183e47b25b5e0e0a4d.txt`):
  `curl "https://api.indexnow.org/indexnow?url=https://logolight.app/&key=5ac2b92d275422183e47b25b5e0e0a4d"`.
- `scripts/make-media.swift` makes the README's GIFs (`docs/media/`) and videos (`site/media/`,
  not uploaded: Safari needs Range requests for `<video>`, which static assets don't answer)
  from the live view's renders, with the effects' real timing. Re-run it after tuning effects.
- **The Mac App Store isn't an option** as the app stands. It relies on private API
  (`CoreBrightness`, App Review guideline 2.5.1), and Mac App Store apps must be sandboxed. The
  fallback path runs `defaults` as root through an admin dialog and can install a sudoers rule,
  neither of which is possible in the sandbox. Distribute it directly instead (Developer ID +
  notarization, e.g. GitHub Releases).
- The direct-control path was verified working with the hardened runtime (ad-hoc), with no
  entitlements needed.

## Decisions (the user's call)

- **Bundle ID**: `app.logolight.LogoLight`, after the user's domain, logolight.app (chosen
  2026-11-07, replacing the placeholder `io.github.logolight.LogoLight`; the user's settings were
  copied over with `defaults export`/`import`). Don't change it after the first release: that
  resets the saved preferences and Launch at Login, and orphans placed Control Center controls.
- **License**: MIT (chosen 2026-11-07); the repo went public with the 1.0.0 release. The website is
  in `site/` (Cloudflare Workers static assets, `logolight.app`). Donations go to
  buymeacoffee.com/arkon and never state an amount (the user's rule). On the site, the Apple
  logo appears only inside LogoLight's own renders (the user's choice, given Apple's trademark
  rules).

## Status

See `git log` for history. Done and verified on the MacBook:
- On/off without a password, with fades.
- Effects (Breathe, Pulse, Heartbeat).
- Brightness, including effects peaking at it and turning on at it (`tools/livecheck`).
- Launch at Login.
- The documented-command fallback with the admin dialog, plus the optional sudoers rule.
- The `make install` flow.

The menu's control panel (`Sources/LogoLight/ControlPanel.swift`) was asked for as "nice sliders
so it looks like an iOS app, keep it simple", then specified: "one slider for turn logo off, then
the other sliders get greyed out, when its on then the other sliders are for the different
effects". So "slider" meant iOS-style switches: one for the logo and one per effect (at most one
on), all greyed out while the logo is off, keeping their state. The Brightness slider is the one
real slider, and greys out with them (one 0.22 s fade of their rows, as soon as the switch is
flipped, not when the logo's fade ends). The user then asked for the whole menu to be "much more
narrower", then "a little bit more narrow" and "remove the about logolight option"
and "the Q shortcut it terrible off to the right side". The menu has no About item and no ⌘Q,
whose shortcut column alone would make it 190 points wide. At their request the panel is 170
wide, measured:
- The widest row is Heartbeat's: the text column starts at 40, the label needs 61 (13 pt; 64 with
  Bold Text), then at least 4, the switch 40 and 8 to the card's edge (the tiles' inset), so 153
  (156); plus the 6-point margins, 165 (168). "Backlight" (the user renamed "Apple Logo", and on 2026-11-10 renamed it again, to
  "LogoLight", which fits: the renderer reports no truncated label) needs
  56.5, Breathe 47.5, Pulse 33. The renderer reports no truncated label.
- The menu's own items need 143 ("Launch at Login", "Quit LogoLight"), or 153 with
  "Disable Password", so the panel sets the menu's width.
- The switches are 40 × 24 with a round knob 20 across, about an iOS switch's proportions: the
  user chose them over a regular `NSSwitch`'s size on macOS 27 (54 × 24 with a 32 × 20 capsule
  knob, which would need a 179-point panel).

The panel's order is the user's: the LogoLight switch (then called Backlight) first ("so its much easier to enable,
disable it"), then the live view, then the brightness slider (its own card), then the effects.
The live view is drawn as the lid of this MacBook Pro in its real proportions and
its own finish, space black or silver (`MacFinish`, read from the device tree's `housing-color` and
Launch Services' device types). They also asked for a live view "so fully synced up": `LogoPreview` shows
`LogoController.liveGlow`, read from the hardware on each frame (a display link, at 60 Hz) while
the menu is open. With the menu closed, only a 10 s refresh runs, which keeps the menu bar icon in
step with changes made elsewhere (every second while the menu is open).

The user also reported "the keyboard is glowing at the same time". The fix keeps the keyboard
steady, on the assumption that this was unwanted; they weren't asked. If they like it, it could
become an option.

Seen working in the real menu: the effect switches and the slider (the user's saved settings
changed).

**Checked on the MacBook with `tools/livecheck`** (2026-11-07, build 87; not yet watched by eye):
- A level in between is eased onto with a few short fades instead of a fade cut short at
  speed (docs/corebrightnessd.md, "Easing onto a level"): the slider, turning on at a brightness,
  a wake or launch, and effect peaks, whose hold is shortened to make up for it. Five slider
  clicks each took 0.35–0.42 s, slowed to 7–19% of their top speed in the last 60 ms, went back
  0.000 and ended within 0.002 of the level. The keyboard's duty dipped by 0.02–0.03 from about
  0.15 during each; whether that shows is for the eye.
- A drag ends at its level; a relaunch after a level held going up goes straight to the saved
  level with no bump; turning on with Pulse chosen rises steadily from dark; a wake handled
  through `scheduleWake` keeps the level; Pulse, Heartbeat and Breathe peak at the brightness
  (Heartbeat 0.007 above it).

**Changed since the last look by eye** (watch the logo):
- The landings above: that each slows to a stop and the keyboard doesn't visibly dim.
- The time a peak's easing takes is taken from the holds after it, so effects keep their cycle
  length; Heartbeat's rest gets shorter by about 0.26 s at brightness 0.5, since its holds after
  the beats are too short. Ask the user whether that rhythm looks right, or whether its beats
  should stay sharp instead.
- Effects have longer rises than falls (starting values in `LogoEffect.cycle`, to tune by eye),
  and turning on with an effect starts it with a rise from dark instead of a separate fade in.
- Nudging the slider at the top and back should end at normal full brightness (livecheck only
  goes back to 1 from a level in between). A followed target missed by more than 0.02 gets a
  new fade, and a fade cancelled as its sleep returns writes nothing more.
- Choosing None, a wake and launch fade over 0.8 s instead of 0.25 s. Sleeps have a 2 ms
  tolerance, and App Nap is held off while animating.
- Without direct control, the first admin dialog also installs the sudoers rule, in one script
  (the install, quietly, then the command), and says so in its prompt; the user asked for the
  password to be needed only once, by default. The menu item is now **Disable Password**.
  Unchecking it sets the app's `KeepsPassword` default, so the rule isn't installed again. To try
  it on the MacBook, the controller has to be given no emitter, since corebrightnessd normally
  takes every change.

**Changed since the last look at the real menu** (drawn offscreen only; open the menu with
`LOGOLIGHT_OPEN_MENU` when the user isn't working):
- The switches' knob can also be dragged. Check that they're blue on the very first frame, and
  that a drag works inside the menu.
- The menu opens on mouse-down. Check a quick click, press-drag-release onto an item, and that
  Option-click toggles the logo without the menu flashing.
- After a flip, the switch stays usable and the rows grey out or come back at once. Flip
  quickly back and forth during a fade: only the last flip should be applied after it, and
  on-off-on shouldn't blink the logo (`tools/livecheck` can't flip the panel's switch).
- A password dialog or an error alert closes the menu first, including when corebrightnessd
  rejects a direct switch and it falls back to the dialog (`willPromptForPassword`). Without
  direct control, a flip that `sudo` makes (the rule is installed) leaves the menu open, with the
  switch disabled until it's done.
- `pkill LogoLight` now quits cleanly (the logo returns to normal), and the make targets wait
  for it to exit before opening the new build. One that's blocked (a password dialog is open)
  can't take the signal until it's answered, so after 2 s they kill it instead (checked with a
  stand-in process only).
- Closing the lid with an external display attached pauses an effect, and opening it resumes
  it; connecting an external display with the lid open changes nothing, also after a sleep and
  wake during which a display was unplugged.

**The Control Center control** (2026-11-07, build 88): built, registered (`pluginkit -mAvvv -p
com.apple.widgetkit-extension` lists `app.logolight.LogoLight.Controls`), and its port checked
against the installed app with a small client built from `ControlLink.swift`: state, off and on
were answered in 2-3 ms, and the logo followed. A sandboxed test client could look the port up
with the entitlement and couldn't without it. Not yet seen by the user: the control in Control
Center's Edit Controls (under LogoLight, "Backlight"), a tap, and the control following the
menu's switch. Update: the user placed Backlight and tapped it; the log shows
`SetBacklightIntent.perform()` running in the extension and the logo turned off. After review: sends are serialized in
the extension (CF shares one remote port per name, and an invalidate lost other callers'
answers), a request that reached the app but wasn't answered isn't sent again (the app may be
showing the password dialog), a request for the state the switch already shows does nothing
(it used to fade the logo out and in), and a tap the fallback path drops while busy fails as "busy".
The app has an icon (`scripts/make-icon.swift`, also put in an asset catalog by `build-app.sh`
when Xcode's actool is there). It has no Apple logo, which Apple doesn't allow in icons. On the
user's Mac, Control Center's gallery kept showing the generic app icon (a grey grid on macOS 26+)
that macOS drew while the app had none: restarting ControlCenter and chronod, re-registering,
new versions, the real SDK and a reboot didn't help. A copy under a fresh bundle ID showed the
icon at once, so new installs are fine. What fixed it was clearing the system icon cache
(`sudo rm -rf /Library/Caches/com.apple.iconservices.store`, then restart), done by the user.
Gallery entries also stuck: chronod only adds or updates a control's kinds, so removed controls
stayed listed until the extension was unregistered (`pluginkit -r`, `lsregister -u`) and
registered again. chronod logs "purging instead because we shouldn't cache it ... isApple? false"
for this extension, as it did for every ad-hoc and Developer ID probe; that may only mean it
fetches the control's description when the gallery is opened.

**The battery indicator** (asked for on Reddit: "if its bright you have a full battery and it slowly
dims as your battery runs out"): a Battery switch under the brightness slider, in its card. While
it's on, the brightness is the battery's charge (100% is normal brightness, handed back to the
system), the slider greys out and shows it, and effects peak at it. The slider's own value is kept
(`LogoController.chosenBrightness`, saved as before) for when it's turned off; the switch is saved
as `FollowsBattery`. The charge comes from IOKit's power sources (`Battery.charge()`), re-read on
`kIOPSNotifyAnyPowerSource` (public; it fires about once a minute here, the percent-only one is
private), on a wake, and at launch, and only while the switch is on. A charge change is eased onto
like a slider click. Checked with `tools/livecheck` (2026-11-08, a stand-in charge stepped 70% →
69% → 40%, Pulse at 40%, off, 100%): every landing within 0.002, smooth, no bounce. Not yet seen
in the real menu, or followed through a real discharge.

**The charging light** (2026-11-09, asked for as "pulse when it's asleep or being charged, like the
sleep light of the old days"; branch `breathe-while-charging`): a Charging switch under Battery, in
the brightness card, saved as `BreathesWhileCharging`, off by default. While it's on and the battery
is charging (`Battery.powerState()`, IOKit's `Is Charging`: false on power when the battery is full
or held at a limit such as Optimized Battery Charging's 80%), Breathe plays in place of the chosen
effect (`LogoAnimator.standInEffect`), peaking at the brightness (or the charge, with Battery on).
The chosen effect keeps its value and its switch, and comes back when charging stops. Choosing an
effect while it breathes doesn't restart the breathing; a Morse message carries on and the breathing
follows it. It stands in for Sound too: the tap stops while it breathes and starts again after, so
Sound chosen for the first time while it breathes asks for its permission (or shows its alert) only
when charging stops. Charging is read only while the switch is on: on `kIOPSNotifyAnyPowerSource` (which also
fires on plugging in and unplugging), on a wake, and at launch. **It starts at the plug-in**: on the
MacBook, macOS said "AC attached; not charging" for about a minute after the charger went in
(`pmset -g batt` every second: plugged in at 18:31:33, "charging" by 18:32:38), so the light started
late, and the user asked for it to breathe "as soon as its plugged in and the battery is not at 100%
... until it really notices that its not charging". A plug-in with the battery not full now starts it
at once (`isAwaitingCharge`), until charging starts (it carries on, without a restart), the Mac is
unplugged, the battery is full, or 2 minutes pass (`chargingStartWait`; a battery still not charging
is taken to be held at a limit). Only a plug-in that's seen starts it, not a launch or the switch
turned on while plugged in. That wait uses its own injected timer (`wait`; `FakeTimer` in the tests),
since `FakeClock`'s sleeps return at once and move the logo's clock. **The asleep half isn't possible**:
nothing runs while the Mac sleeps, and corebrightnessd darkens the logo with the display
(WillSleep/DidSleep give a target of 0, and `bklb-backlight@0` reads `enabled = No`). A display
asleep with the Mac awake might be lit by telling the logo's module `DisplayPowerStateEvent` =
DidWake, as `ClamshellUpdate` is overridden for the lid, but on a laptop the Mac usually sleeps soon
after its display does, and the display-ready gate would hold back every rise from dark; not tried.
The row makes the panel 487 points tall (450 before); the pictures were drawn again for 1.3.0.
Built and tested on the Mac mini (256 tests; the panel drawn offscreen, no truncated labels). On the
MacBook, the user saw it breathe slowly with a real charger (a debug build of the branch, before the
plug-in wait), late as above. `tools/livecheck --charging` (a stand-in for charging) passed there on 2026-11-10, before 1.3.0
(see the release's note above). **Not yet seen:** the plug-in wait with a real charger.

**Lit with Lid Closed** (2026-11-08, asked for on Reddit): a menu item, off by default and saved as
`LightsWithLidClosed`, with a second line, "External display only" (`NSMenuItem.subtitle`, macOS
14.4+; 163 points at most, and `NSMenu` measured the menu still 170 wide). The user closed the lid
without an external display, where the Mac sleeps and the logo goes dark with it, and took that
for the option not working; it was out of the menu (1.1.0 shipped without it) until the user asked
for it back, explained in short words that don't widen the menu. With the lid closed and an external display, the logo is told the lid is
open and the keyboard that it's closed (docs/corebrightnessd.md, "The lid"). The app handles the
built-in display going away as a sleep, then a wake a second later, once `CBClamshellState`
shows the daemon has handled the lid; with the option off, that wake darkens a held level, which
the daemon alone left lit (it did before this, too). "Lit with Lid Closed" needs 158 points, so
the menu stays 170 wide. Checked on the MacBook with `tools/livecheck --lid`, the lid really
closed (second run, all ok): with the option off the held logo went dark; with it on it
relit at 0.5, two landings eased on (11% and 10% of top speed at the stop, no bounce), Pulse kept
its cycle (2.16–2.17 s), Heartbeat, off and on, the option off and on, a quit (dark) and a
relaunch (lit) all worked, and the keyboard stayed at 0 throughout and relit when the lid opened.
Not yet seen: the menu item in the real menu, the app's own screen-change handling (livecheck
calls the same controller methods), the logo by eye, and whether the external display changes
when the logo is lit this way.

**Lit with Lid Closed on power, with no display** (2026-11-10, after 1.3.0; the user: "when I close
the lid, while charging for example it still does not glow, still not working try to fix that"). The
user closes the lid with no external display, where the Mac sleeps. `tools/probes/lidawake` (the
user closed the lid for it) showed that kept awake, the Mac lights the logo with the same lid
override (docs/corebrightnessd.md, "The lid"). So while the option and the logo are on and the Mac
is plugged in, the app turns lid sleep off (`LidSleepBlocker`, updated in `updateMenu`): the root
domain's `kPMSetClamshellSleepState`, with `PreventSystemSleep` and `PreventUserIdleSystemSleep`
assertions, the three the probe held. A first build held `PreventSystemSleep` alone: the Mac then
went into a dark wake when the lid closed ("Entering DarkWake state due to 'Clamshell Sleep'" in
`pmset -g log`) and the logo stayed dark; the user: "I closed the lid, its not working...". The
kernel keeps the setting after the process is gone, so the app starts a guard (`LogoLight
--lid-guard <pid>`, the same binary) that turns lid sleep back on when the app exits, however it
ends; killing the app with SIGKILL made the guard exit (that it had reset the setting can't be read
back). The assertions also hold off idle sleep on power while the option is on, which the user
wasn't asked about. Unplugged, it's all released (a Mac in a bag sleeps). `LidObserver` (the root domain's clamshell notification) tells the app the lid moved,
since the built-in display stays online and awake to CoreGraphics; `SystemHardware` counts it as
off while the lid is closed, and `canLight` allows a closed lid with no display connected. The
item's second line is "On power or a display" (160 points). The app logs lid events (`log show
--predicate 'subsystem == "app.logolight.LogoLight"'`). Codeman's own keep-awake (`keepAwake.lid`
in its `desktop.json`) does the same job while Codeman runs. 273 tests pass; an ad-hoc build is
installed on the MacBook and holds the assertions. The probe's last step once left the logo dark
with the lid open (docs/corebrightnessd.md: a client's DidSleep), which the user saw as "no logo on
at all now". **Not yet seen:** the app itself with the lid
really closed (**seen by the user on 2026-11-10 with the second build: "finally its working"**, and
**1.3.1 shipped the same day**: build 169, commit e859ecd, tag `v1.3.1`, notarized with no issues, on
the site and as a GitHub Release, and installed on the MacBook; the README, site and `llms.txt` say
"on power or with an external display", and the README's menu GIFs were drawn again for the item's
second line). Still not seen: the lid opening again, unplugging with the lid closed, and
whether `screensDidSleep` arrives there.

**Lid sleep didn't stay off** (issue #11, momorious, 2026-11-21: with 1.3.1 and 1.4.0 the light went
off at a closed lid on power "until setting gets disabled and re-enabled", and again "the next
time"; the user, 2026-11-24: "take care of that"). The kernel has one bit for lid sleep, and it's
powerd's: powerd turns lid sleep off before the Mac sleeps and back on 5 s after every wake, by what
it wrote last, and the app wrote the bit once (docs/corebrightnessd.md, "Lid sleep"; read from
xnu's and powerd's sources; powerd's own way of keeping lid sleep off for a process, an assertion
with `kIOPMAssertionAppliesOnLidClose`, needs an Apple entitlement). `LidSleepBlocker` moved to LogoLightCore
(`LidSleep.swift`, tests in `LidSleepTests.swift` against `FakePowerManagement`, a fake kernel and
powerd). It writes the bit again on every menu update, every 2 s while it holds, when the lid moves
or a display comes or goes, and after a wake, when it takes its assertions anew first so powerd's
write comes before its own. It also no longer turns lid sleep back on while an external display is
connected: powerd has it off then with the same bit, for clamshell mode, and by the sources 1.3.1
and 1.4.0 put a Mac with its lid closed in front of a display to sleep when the logo or the option
was switched off or the app quit (not reported, not tried). The app logs "lid sleep was back on
while keeping awake" when the kernel says so at a lid event. PR #12 (branch `lid-sleep-kept-off`),
301 tests, merged 2026-11-25 (4a5a26f) at the user's word ("merge the PR and make a new release"),
with its checks still open.
**Not checked on the MacBook with a real lid** (its session was offline on 2026-11-24 and 25; on
2026-12-20 it was on battery, with the option off, and reached only over SSH, so the user was told
the first check below instead): on the Mac mini, which has
no lid, the real assertions, kernel call and guard were run once from a scratch program. To check:
install the build, sleep the Mac from the Apple menu, wake it, wait 10 s, then close the lid on
power with no display (the logo should stay lit, where 1.4.0 goes dark); and with an external
display and the lid closed, switch the logo off and on and quit LogoLight (the Mac should stay
awake). An executable that uses `SystemLidSleep` has to hand `--lid-guard` to `LidSleep.runGuard`
first thing, as the app's `main.swift` does: the guard is the same executable, and a scratch program
that didn't started itself over and over. Not looked at then: plugged in while asleep behind a closed
lid, the app starts holding in a dark wake, where the Mac would then stay, logo dark (read from the
code). The reporter then found exactly that with 1.4.1 (below).
**1.4.1 shipped 2026-12-20**: build 215 (commit 0061aa1, tag `v1.4.1`), after the reporter asked
on #11 "When do you finally plan to release the update?" (the user: "take care of that and make the
new release"). It waited from 2026-11-25 for a Mac that could notarize it: the MacBook was away, and
the Mac mini can sign but not notarize. It was built and signed on the Mac mini and notarized
through the MacBook, the user running the one `notarytool` command there (see "Which Mac"):
Accepted, and "Notarized Developer ID" to `spctl` on both Macs. Out the same hour: the GitHub
Release (the notes that waited in the draft), the Homebrew tap (its workflow's install test passed)
and a reply on #11. Before publishing, the notarized build was put on the MacBook over SSH in place
of the Homebrew-installed 1.4.0 (brew there still records 1.4.0) and started: no crash and no error
logged, the settings kept, the control registered as 1.4.1, and, on battery with the option off, no
assertions held and no guard running, as it should be. **The lid fix itself has still not been
tried with a real lid**: both checks above are open, and the user knows.
**The website has 1.4.1 since 2026-12-22** (`make deploy` from the Mac mini; the page, `llms.txt` and
the zip, whose sha256 is the release's, checked on the live site within seconds; IndexNow told).
It served 1.4.0 for the two days between: wrangler's login on the Mac mini had expired, a first
device login ran out unapproved, and the session stopped right after the user approved a second.

**A charger connected behind the closed lid leaves the logo dark** (#11 again, momorious on 1.4.1,
2026-12-20: "When the lid is closed and I connect the charger then the logo just briefly lights up
for a fraction of a second and then goes and stays dark and does not breathe. It only breaths when
I connect the charger with the lid open when I then close the lid."). So the lid closing on power
works for them now, which is all that's known of 1.4.1's fix on a real lid. The issue is open
again, with a reply (2026-12-22) that this is a second case and is being looked into; nothing is
promised there.
- Known: on the MacBook a plug-in during sleep gives a dark wake (docs/corebrightnessd.md, the end
  of "Lid sleep"), and by the code the app starts holding in it (`updateSleepBlocker()`, on the
  power source change), so the Mac stays in the dark wake, where the logo's module keeps it dark.
- Not known: what lights it. The likeliest is a full wake, by `IOPMAssertionDeclareUserActivity`
  when the app starts holding behind a closed lid with no display; the app's wake handling should
  then do the rest, if `didWakeNotification` comes for a dark wake made full (if not, call
  `scheduleWake()` then). The other candidate is a client's `DisplayPowerStateEvent = 2` in the dark
  wake, a key LogoLight has never written.
- `tools/probes/plugwake` tries both in one closing of the lid, and logs the Mac's wake state and
  the LEDs. It's built and on the MacBook, with a wrapper that quits LogoLight for it and starts it
  again: `~/logolight-plugwake` (`plugwake`, `run.sh`; `./plugwake --dry` over SSH read the logo
  there). **It hasn't been run**: asked on 2026-12-22 to do the lid steps, the user chose "Later",
  with no fix attempted blind. To run it: `sh ~/logolight-plugwake/run.sh` in the MacBook's
  Terminal, or from the Mac mini `ssh mbp-lee 'cd ~/logolight-plugwake && nohup sh run.sh >
  /dev/null 2>&1 &'`; then, at the MacBook: unplug the charger, close the lid, wait 30 s, plug the
  charger in, keep the lid closed until it says "Done" (about a minute; 90 s if nothing is heard),
  open the lid. Read `~/logolight-plugwake/plugwake.log` and the end of `pmset -g log`.
  Codeman's desktop app mustn't be running for it: its `keepAwake` there is `lid: true` with
  `acOnly: false`, so the Mac wouldn't sleep at the closed lid.

**Morse code** (PR #1 from johnseth97, 2026-11-07, built on a Mac without the logo; merged
2026-11-08): `MorseCode` (LogoLightCore) turns a message into
`FadeStep`s with standard timing (dot 1 unit, dash 3, gaps 1/3/7, unit 0.2 s = 6 wpm), and
`LogoAnimator.startMorse` plays them once or in a loop, in place of the effect, which comes back
afterwards. Morse always flashes at full brightness: easing onto a level in between takes ≥ 0.15 s
(`land`), which would smear dots. Edges are 0.04 s fades. Tests (`MorseTests.swift`) measure the
flashes in the fake's 1 ms trace. Choosing an effect stops a message; turning the logo off or a
display sleep drops a message sent once and pauses a loop. The panel has a MORSE CODE card: a field,
play (`play.fill`, `stop.fill` while a message is sent) and a loop switch (`repeat`, accent-filled
when on, saved as `MorseLoops`; flipping it while a message is sent changes whether it carries on
after this pass, without restarting it). Loop was first a second play button that looped at once;
the user pressed loop and then play, as in a music player, and play (once) replaced the loop
after one pass, so it's a switch now (2026-11-08). On the MacBook
(`tools/livecheck --morse`, 2026-11-08) the first run cut dots short, one to 34 ms: a rise from
dark waits for corebrightnessd's display-ready gate (a frame from the display), 0–0.17 s with an
idle screen, and the flash was timed from the write. Morse now times each flash from when the logo
starts to rise (`timedFade(… waitingForRise:)`) and keeps every hold, so a held-back rise only
lengthens the gap before it; the fake can hold rises back (`FakeDaemon.riseDelay`). Two runs since:
flashes within 0.017 s of their length, gaps inside a letter 1.05–1.62 units and between letters
3.05–3.29, the keyboard's duty down by at most 0.007. A later run, with nothing changing on screen,
had rises held back the full 0.5 s, so the app now has the display show a frame at each rise from
dark (`onRiseFromDark`: the menu bar icon's opacity goes between 1 and 0.99, which can't be
seen); with that, a looping SOS's gaps stayed within 0.17 units of their length. Effects get it
too. Not yet watched by eye. Typing in the field inside the open menu was checked by the PR's
author (2026-11-07, with `LOGOLIGHT_SIMULATE=1`) and works.
`LOGOLIGHT_SIMULATE=1` (debug) runs the app against `SimulatedEmitterService`, a wall-clock
stand-in for corebrightnessd, so the live view can be watched on any Mac.

**Sound** (2026-11-09, asked for as "sync up the sound that is playing with the lighting"): a
fourth effect switch, "Sound", under Heartbeat in the EFFECTS card (`LogoEffect.sound`, saved as
the effect like the others, peaking at the brightness, paused and resumed with them). The sound
comes from a Core Audio process tap on every app's output (`SystemAudioLevel`, macOS 14.2+; the
row is hidden where `SystemSound.source()` is nil), metered by `LoudnessMeter` (fast-release
envelope against a slowly falling ceiling, 24 dB range, silence below -60 dBFS), and the logo
follows it through `SoundFollower` and `LightEmitter.move`/`holdNow` (docs/corebrightnessd.md,
"Following the sound"): a rise runs until the logo catches the sound, a fall until it drops to it
or to dark, a steady level is held once. The level is `peak × loudness²`. If the tap can't start
(`SoundError`), the effect is dropped, `onSoundFailed` runs, and the app shows an alert that can
open the System Audio Recording Only pane; `Resources/Info.plist` has
`NSAudioCaptureUsageDescription`. Checked on the MacBook with `tools/livecheck --sound` (beats at
2 Hz all peaked, the keyboard didn't dim) and `--hear` (the tap heard a system sound, also from a
hardened-runtime binary with no entitlements, with no permission prompt from Terminal). Not yet
seen: the permission prompt from the app itself (and whether a denial makes the tap fail, which
the alert covers, or deliver silence, which would just leave the logo dark), the logo by eye with
real music, the Sound row in the real menu, and the cost of the 33 Hz polling on battery. The
panel renders show the row fits (no truncated label).

**Lending the logo to Codeman** (2026-11-09, asked for by the user, who also makes Codeman): Codeman's
Mac app blinks the logo with what its AI agents are doing, through the same `DisplayLogicalState`
fades, and declined to while a process named LogoLight ran, so the two never fought. Now LogoLight
steps aside instead: `CodemanLoan` (the contract, also kept in Codeman's
`packages/desktop/src/logo.rs`) reads `~/Library/Application Support/Codeman/logo-fade`, which holds
the blinker's process ID while it moves the logo; `LoanWatcher` looks every second and calls
`LogoController.lend()` / `takeBack()`, taking it back only after the logo has been free for 1.5 s,
since Codeman puts the logo back to normal for a moment between blinks. While lent, `isDisplayAwake`
reads false, so every path that starts an effect or a fade only records the choice; a sleep, a wake,
a launch and a quit write nothing; switching the logo off changes only the setting, with no fade,
and Codeman stops when it sees that. `LogoLightStepsAsideForCodeman` (an integer, 1) in
`Resources/Info.plist` is how Codeman tells this LogoLight from an older one, which it still leaves
the logo to. Codeman waits longer than the watcher's interval after writing the file before it
first moves the logo. Tests: `LoanTests.swift` (244 passed on the Mac mini; four of them fail when
lending doesn't pause or gate the writes). **Not checked on the MacBook**: no `tools/livecheck` run,
and the handover with a real Codeman needs the Codeman side, which isn't released yet. Not decided:
whether the menu should say that Codeman has the logo (the live view already shows its blinking).

**The display's brightness** (2026-11-16, issue #9 from transkatgirl, "Allow logo brightness to be
adjusted independently from display brightness"; the user: "take care of that nd make a new
relase"; branch `display-brightness`, draft PR #10): corebrightnessd lights the logo with
`AppliedNits × Factor`, and `AppliedNits` is the display's nits through `LEPWMBrightnessNitsMapping`,
so a level below 100% dimmed with the display. The first version only raised the level by
`MaxNitsRestriction / AppliedNits` (`LightEmitter.displayHeadroom`); on the MacBook
(`tools/livecheck --display`, a 5 lux room) it held the light where it could, but was fully lit and
still too dim at display 0.40 and below, and strayed on each display change (0.08 → 0.60 lit it to
3 times its light for 1.1 s), since `AppliedNits` ramps over about 0.75 s. The user: "its not 100
working like this". `tools/probes/flatmapping` then showed that a flat mapping, taken at the next
change of the display's nits (even of one; auto-brightness, which is on there, makes them), keeps
`AppliedNits` at the room's maximum at any display brightness: the logo's duty was the same at
display 1.00, 0.30, 0.10 and 0.60 (docs/corebrightnessd.md, "Brightness mappings"). So the app
writes the flat mapping at launch (`LogoController.untieBrightnessFromDisplay()`), saves the
display's own in its preferences (`DisplayBrightnessMapping`, `DefaultsMappingStore`), writes it back
when it quits (`restoreNormalLighting()`), and writes the flat one again if it's lost (every 10 s,
`keepBrightnessUntied()`, and at a wake). The user chose (a): 100% is as bright as macOS makes it
with the display at full, so anyone at 100% gets a brighter logo than before when the display isn't
at full (also those who only switch it on and off), over (b), 100% as the system's own (with the
display down, 99% would be far brighter than 100%). Asked first, the user had chosen it "for
everyone, with no new switch", so the menu and the pictures are unchanged. A mapping is taken only
at a change of the display's nits, and a first version raised the level by the headroom until then;
when the mapping was taken, `AppliedNits` jumped to the maximum within 0.1 s and the logo flashed to
2.6 times its light for half a second. `flatmapping --nudge` showed that writing the display's
brightness back as it is (`DisplayBrightness.rewrite()`, DisplayServices) makes corebrightnessd take a
mapping at once, without the display changing, so the app does that after writing either mapping,
and the headroom is gone (until a mapping is taken, with the display asleep or the logo lent, the
logo dims with the display as before). **Checked on the MacBook** (2026-11-20, 4ba9ab4, through the
MacBook's Claude Code session, see "Which Mac"): `tools/livecheck --display` untied with the display at
0.5 in 0.03 s with the light straight at its level (+0%), held the duty at every display step from
1.00 to 0.08 with no stray, 100% gave the same light at display 0.30 as at full, and quitting put the
display's own mapping in effect at once; the full run was all ok but one landing (0.21 → 0.5 slowed
to 36% of its top speed, ABRUPT; 10% in the run before, and fades are main's code). Pulse's LED duty
read up to 35% over its level once, on the first Pulse after the display steps (display at full,
where both mappings give the same `AppliedNits`), with the `Factor` exactly at the level; not from
this change, not looked into. With the keyboard lit, landings dipped it by 0.01-0.04 and Pulse by
up to 0.05 (from about 0.19). 282 tests pass. The app itself (`make install`, ad-hoc build 194) had
the flat mapping in effect 3 s after launch and the display's own in effect 3 s after a quit, with the
display's brightness unchanged. **Shipped in 1.4.0** (2026-11-20); its notes say the logo no longer
dims with the display, and to lower the slider if it's now too bright.

**Not yet verified:**
- The live view animating in the real menu, now driven by a display link at 60 Hz. It has only
  been seen drawn offscreen, and `liveGlow` was checked through `tools/livecheck`.
- A real display sleep and wake (not just calling the handlers): with a held brightness, the
  logo should come back at that level, and the keyboard should go dark and relight. The lid
  closing left a held level lit (docs/corebrightnessd.md, "The lid"), and a display sleep may
  too: check that the logo goes dark.
- A way to set the logo's brightness without holding a fade. The `DisplaySelect` route in
  `docs/corebrightnessd.md` turned out to be a dead end (the logo's module ignores the brightness
  keys it would route); `setProperty:withKey:andDisplay:`, which addresses one display, hasn't been
  tried, and might reach the logo without the keyboard.
