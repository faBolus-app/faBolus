# Keeping it running and updating

## Why the app expires

An app you install yourself is signed with a certificate that runs out:

| Account | The app keeps opening for |
| --- | --- |
| Free Apple account | **7 days** |
| Apple Developer Program | **1 year** |

When it runs out, the icon stays but the app won't open. Nothing is lost: install it again.

## Install again (about a minute)

<ol class="cx2-steps">
<li>Connect the iPhone to the Mac.</li>
<li>Open <strong>Developer → faBolus → faBolus → faBolus.xcodeproj</strong>.</li>
<li>Choose your iPhone at the top of Xcode and press <strong>▶</strong> (Run).</li>
</ol>

Your pairing, settings and history stay on the phone, so you don't pair again.

!!! tip "Set a reminder"
    While the app won't open, nothing of faBolus runs: no notifications, no backup urgent low, nothing on
    the watch or in the widgets. Your pump's own alarms carry on, but a Mobi has no screen to show them, and
    its alarms no longer repeat on the phone. On a free account, a weekly calendar
    reminder saves you from finding the app expired when you need it.

## Get the newest version

1. Open **GitHub Desktop**, choose **faBolus** in the repository list at the top left, and click
   **Fetch origin**, then **Pull origin** if it offers it.
2. Quit Xcode. In Terminal, make the project again, since files may have been added. Put
   `FABOLUS_TIME_SENSITIVE=1` in front if you built with it:

    ```sh
    cd ~/Developer/faBolus/faBolus
    ./scripts/generate-project.sh
    ```

3. Open the project and press **Run**.

If the build fails right after an update, see [Troubleshooting](../troubleshoot.md#building-the-app).

### The watch apps

The Apple Watch app is updated with the phone app, as long as you make the project
[with it](apple-watch-build.md#step-1-make-the-project-with-the-watch-app).

The Garmin watch app doesn't expire. Update it when the phone app's update needs it: pull **faBolusGarmin** in
GitHub Desktop the same way, then build and install it again as in
[Garmin watch](garmin-build.md#step-5-build-the-watch-app). When the phone and watch apps are too far
apart to talk, the watch says which one to update.
