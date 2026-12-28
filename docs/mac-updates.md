# The Mac download and its updates

The Mac app is a download. Updates use [Sparkle](https://sparkle-project.org). The app looks once a day, downloads quietly, and installs when you quit. "Check for Updates…" in the app menu looks right away.

An update installs only if it's signed with the update key **and** newer than what you have. Development builds have no feed and never update.

## Making a release

```
bin/mac-release
```

It builds the app with a new build number (the time, like `202612041530`), signs it with the Developer ID certificate, has Apple notarize it, signs the update, and writes the zip (`Wxnderlist-VERSION-BUILD.zip`) and `appcast.xml` into `mac/.release/VERSION-BUILD/`. `--help` lists the options (version, build, feed, key, folder). The feed's address and the bucket are at the top of `bin/mac-release` and `bin/release-helpers/r2-upload`. They're this project's: change them for your own releases.

```
bin/mac-release --publish
```

does all that, then uploads the zip, then the feed. Installed apps find it within a day and install it when they quit; Check for Updates… finds it once the feed's cache has passed.

**Where they go:** a Cloudflare R2 bucket served over https. The feed, `…/mac/appcast.xml`, is built into every app, so it never moves; it's cached for at most 5 minutes (`Cache-Control: max-age=300`). Each zip has its version in its name and never changes, so it's cached for a year (`max-age=31536000, immutable`). After the feed goes up, the newest zip is copied to `…/mac/Wxnderlist.zip` for the download page to link to.

What it needs on the Mac:

- **A Developer ID certificate** for the team in `Signing.local.xcconfig` ("Developer ID Application: …"). Xcode makes the Developer ID profiles itself.
- **Notarizing**: `--notary-profile NAME` (from `xcrun notarytool store-credentials NAME`), or a helper at `/usr/local/libexec/apple-notarize` run through sudo as a separate `release` user that holds the App Store Connect key, so neither you nor an agent working in your shell can read it.
- **Uploading** (for `--publish`): `bin/release-helpers/r2-upload`, installed the same way (see "Publishing").
- **The update key**, by default at `~/.wx-mac-update-key`. **Keep a copy somewhere safe**: lose it and installed apps can't be updated; leak it and someone else can update them. Make a new one only once: `bin/mac-release --new-key PATH`.

To install: unzip it and drag Wxnderlist to Applications. The app carries `wx` too (`Wxnderlist.app/Contents/Helpers/wx`, signed and notarized with the app; Wxnderlist ▸ Install Command Line Tool…).

**Sign in with Apple in the download goes through Apple's web page**, because Apple allows the built-in kind only in apps from the App Store. The download is built with `mac/Wxnderlist/Wxnderlist-DeveloperID.entitlements`, which leaves it out. Its Apple button opens Apple's sign-in page in a sheet instead, when the server offers it (`APPLE_SERVICES_ID`; `WxWeb.AppleWebController` explains the steps). The web app uses the same page. Both find the same account as the iPhone app: same Apple ID, same team, so Apple gives the same user id.

## Publishing

The bucket's keys (read and write, only that bucket) live in a file only the `release` user can read (`~release/.config/wx/r2.env`):

```
R2_ACCESS_KEY_ID=…
R2_SECRET_ACCESS_KEY=…
R2_ENDPOINT=https://<account id>.r2.cloudflarestorage.com
```

`bin/release-helpers/r2-upload` uses them, installed as `/usr/local/libexec/r2-upload` and run as `release` by a sudo rule. It takes one file from the drop folder (`/Users/Shared/apple-release`) and nothing else:

- `Wxnderlist-VERSION-BUILD.zip` goes to `mac/`, cached for a year. One that's there already is refused: a zip never changes.
- An Android release's files go to `android/` the same way (docs/android.md, "Releases").
- `appcast-BUILD.xml` goes to `mac/appcast.xml`, cached for 5 minutes, only if the zip it names is there; then that zip is copied (inside the bucket) to `mac/Wxnderlist.zip`, also 5 minutes, for the download page.

The keys go to curl on stdin (S3 signing, `--aws-sigv4`), never on a command line. To install it, or after changing it (with your own user name):

```
sudo install -o root -g wheel -m 755 bin/release-helpers/r2-upload /usr/local/libexec/r2-upload
echo "$USER ALL=(release) NOPASSWD: /usr/local/libexec/r2-upload" | sudo tee /etc/sudoers.d/r2-upload
sudo chmod 440 /etc/sudoers.d/r2-upload && sudo visudo -c
```

`sudo visudo -c` should end with "parsed OK" for every file. `sudo -n -l` then lists it, and `bin/mac-release --publish` uses it.

## Tests

- `bin/update-check` updates a real older app to a real newer one, and checks that a changed, forged or older update is refused. It uses `bin/mac-release --ad-hoc`: quick, unsigned builds only this Mac opens.
- `UpdateSettingsTests`: when updating is on.
